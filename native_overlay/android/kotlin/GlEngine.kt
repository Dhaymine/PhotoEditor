package __PKG__

import android.graphics.Bitmap
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES30
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Surface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android GPU engine (OpenGL ES 3.0+). All GL work runs on one thread, so
 * calls are applied in the order Dart sends them.
 *
 * Per frame: BASE pass (image -> linear RGBA16F at viewport size), one ADJUST
 * pass per mask (ping-pong), FINAL pass (sRGB + overlay + dither).
 */
class GlEngine(private val registry: TextureRegistry) : MethodChannel.MethodCallHandler {

    private class CompSet(val maskId: String) {
        var n = 0
        val type = IntArray(8)
        val op = IntArray(8)
        val inv = IntArray(8)
        val p0 = FloatArray(32)
        val p1 = FloatArray(32)
    }
    private class SceneMask(val comps: CompSet, val adj: FloatArray)
    private class Target(val tex: Int, val fbo: Int)
    private class Decoded(val bitmap: Bitmap, val fullW: Int, val fullH: Int)

    private val tag = "MaskingGl"
    private val main = Handler(Looper.getMainLooper())
    private val glThread = HandlerThread("masking-gl").also { it.start() }
    private val glh = Handler(glThread.looper)
    private val decodeExec = Executors.newSingleThreadExecutor()
    private val renderPending = AtomicBoolean(false)

    private var entry: TextureRegistry.SurfaceTextureEntry? = null
    private var surface: Surface? = null

    // ---- GL-thread state ----
    private var dpy: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var ctx: EGLContext = EGL14.EGL_NO_CONTEXT
    private var cfg: EGLConfig? = null
    private var pbuf: EGLSurface = EGL14.EGL_NO_SURFACE
    private var win: EGLSurface = EGL14.EGL_NO_SURFACE
    private var glReady = false
    private var maxTex = 2048
    private var surfW = 0
    private var surfH = 0

    private var progBase = 0
    private var progAdjust = 0
    private var progFinal = 0
    private var progDab = 0
    private var progComp = 0
    private var vao = 0
    private var dabVbo = 0
    private val locCache = HashMap<String, Int>()

    private var imgTex = 0
    private var imgW = 1
    private var imgH = 1
    private var maskW = 1
    private var maskH = 1
    private var maskHalf = true
    private var zeroTex = 0
    private var stroke: Target? = null
    private val layers = HashMap<String, Target>()

    // Viewport-sized linear-light targets.
    private var tB: Target? = null
    private var tA: Target? = null
    private var tC: Target? = null

    private var scale = 1f
    private var offX = 0f
    private var offY = 0f
    private var showOriginal = false

    private var sceneMasks: List<SceneMask> = emptyList()
    private var overlayComps = CompSet("")
    private var overlay = 0.55f
    private var showOverlay = false

    private var strokeMaskId: String? = null
    private var strokeMode = 0
    private var strokeOpacity = 1f
    private var strokeFeather = 0.5f

    // =====================================================================
    // Channel
    // =====================================================================
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "openImage" -> {
                openImage(call.argument<String>("path")!!, result)
                return // replies asynchronously
            }
            "resizeViewport" -> {
                val w = call.argument<Int>("w")!!
                val h = call.argument<Int>("h")!!
                entry?.surfaceTexture()?.setDefaultBufferSize(w, h)
                post { resizeSurface(w, h); requestRender() }
            }
            "setViewTransform" -> {
                val s = call.argument<Number>("scale")!!.toFloat()
                val ox = call.argument<Number>("offsetX")!!.toFloat()
                val oy = call.argument<Number>("offsetY")!!.toFloat()
                val vw = call.argument<Number>("viewportW")!!.toFloat()
                post {
                    val ratio = if (vw > 0f && surfW > 0) surfW / vw else 1f
                    scale = s * ratio
                    offX = ox * ratio
                    offY = oy * ratio
                    requestRender()
                }
            }
            "setShowOriginal" -> {
                val v = call.argument<Boolean>("value") ?: false
                post { showOriginal = v; requestRender() }
            }
            "setScene" -> {
                val masks = call.argument<List<Map<String, Any>>>("masks") ?: emptyList()
                val overlayId = call.argument<String>("overlayId") ?: ""
                val oc = call.argument<List<Map<String, Any>>>("overlayComponents") ?: emptyList()
                val ov = call.argument<Number>("overlay")!!.toFloat()
                val so = call.argument<Boolean>("showOverlay") ?: false
                post {
                    sceneMasks = masks.map { m ->
                        val adj = m["adj"] as List<*>
                        SceneMask(
                            parseComps(m["id"] as String, m["components"] as List<*>),
                            FloatArray(9) { (adj[it] as Number).toFloat() }
                        )
                    }
                    overlayComps = parseComps(overlayId, oc)
                    overlay = ov
                    showOverlay = so
                    requestRender()
                }
            }
            "beginStroke" -> {
                val id = call.argument<String>("maskId")!!
                val erase = call.argument<Boolean>("erase") ?: false
                val op = call.argument<Number>("opacity")!!.toFloat()
                val fe = call.argument<Number>("feather")!!.toFloat()
                post {
                    layer(id)
                    strokeMaskId = id
                    strokeMode = if (erase) 2 else 1
                    strokeOpacity = op
                    strokeFeather = fe.coerceIn(0f, 1f)
                    clearTarget(stroke)
                }
            }
            "addDabs" -> {
                val data = call.argument<FloatArray>("data")!!
                post { drawDabs(data); requestRender() }
            }
            "endStroke" -> post {
                compositeStroke()
                strokeMode = 0
                requestRender()
            }
            "cancelStroke" -> post {
                clearTarget(stroke)
                strokeMode = 0
                requestRender()
            }
            "clearBrush" -> {
                val id = call.argument<String>("maskId")!!
                post {
                    clearTarget(layer(id))
                    clearTarget(stroke)
                    strokeMode = 0
                    requestRender()
                }
            }
            "dropBrush" -> {
                val id = call.argument<String>("maskId")!!
                post {
                    layers.remove(id)?.let { delete(it) }
                    requestRender()
                }
            }
            "close" -> {
                post { releaseGl() }
                entry?.release()
                entry = null
                surface?.release()
                surface = null
            }
            else -> {
                result.notImplemented()
                return
            }
        }
        result.success(null)
    }

    private fun post(block: () -> Unit) {
        glh.post {
            try {
                block()
            } catch (t: Throwable) {
                Log.e(tag, "GL task failed", t)
            }
        }
    }

    private fun parseComps(id: String, list: List<*>): CompSet {
        val cs = CompSet(id)
        cs.n = minOf(8, list.size)
        for (i in 0 until cs.n) {
            val c = list[i] as Map<*, *>
            cs.type[i] = (c["type"] as Number).toInt()
            cs.op[i] = (c["op"] as Number).toInt()
            cs.inv[i] = (c["invert"] as Number).toInt()
            val p0 = c["p0"] as List<*>
            val p1 = c["p1"] as List<*>
            for (j in 0 until 4) {
                cs.p0[i * 4 + j] = (p0[j] as Number).toFloat()
                cs.p1[i * 4 + j] = (p1[j] as Number).toFloat()
            }
        }
        return cs
    }

    private fun fail(result: MethodChannel.Result, code: String, t: Throwable) {
        Log.e(tag, code, t)
        main.post { result.error(code, t.message ?: t.toString(), null) }
    }

    // =====================================================================
    // Open image
    // =====================================================================
    private fun openImage(path: String, result: MethodChannel.Result) {
        if (entry == null) {
            val e = registry.createSurfaceTexture()
            entry = e
            surface = Surface(e.surfaceTexture())
        }
        val id = entry!!.id()
        glh.post {
            try {
                ensureGl()
            } catch (t: Throwable) {
                fail(result, "gl_init_failed", t)
                return@post
            }
            val maxLong = minOf(4096, maxTex)
            decodeExec.execute {
                try {
                    val d = decode(path, maxLong)
                    glh.post {
                        try {
                            uploadImage(d)
                            main.post {
                                result.success(
                                    mapOf(
                                        "textureId" to id,
                                        "width" to d.fullW,
                                        "height" to d.fullH,
                                        "orientation" to 1,
                                        "colorSpace" to "sRGB"
                                    )
                                )
                            }
                            requestRender()
                        } catch (t: Throwable) {
                            fail(result, "upload_failed", t)
                        }
                    }
                } catch (t: Throwable) {
                    fail(result, "decode_failed", t)
                }
            }
        }
    }

    /**
     * Decodes to an sRGB ARGB_8888 proxy (long side <= maxLong). ImageDecoder
     * applies EXIF orientation. Wide-gamut sources are converted to sRGB.
     */
    private fun decode(path: String, maxLong: Int): Decoded {
        val src = ImageDecoder.createSource(File(path))
        var iw = 0
        var ih = 0
        var bmp = ImageDecoder.decodeBitmap(src) { dec, info, _ ->
            iw = info.size.width
            ih = info.size.height
            val long = maxOf(iw, ih)
            if (long > maxLong) dec.setTargetSampleSize((long + maxLong - 1) / maxLong)
            dec.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            dec.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
        }
        if (bmp.config != Bitmap.Config.ARGB_8888) {
            val c = bmp.copy(Bitmap.Config.ARGB_8888, false)
            bmp.recycle()
            bmp = c
        }
        val swap = bmp.width != bmp.height && ((bmp.width > bmp.height) != (iw > ih))
        return Decoded(bmp, if (swap) ih else iw, if (swap) iw else ih)
    }

    // =====================================================================
    // EGL / GL setup
    // =====================================================================
    private fun ensureGl() {
        if (glReady) return
        dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val v = IntArray(2)
        check(EGL14.eglInitialize(dpy, v, 0, v, 1)) { "eglInitialize failed" }
        val attrs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGLExt.EGL_OPENGL_ES3_BIT_KHR,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_NONE
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val n = IntArray(1)
        check(EGL14.eglChooseConfig(dpy, attrs, 0, configs, 0, 1, n, 0) && n[0] > 0) {
            "no ES3 EGL config"
        }
        cfg = configs[0]
        ctx = EGL14.eglCreateContext(
            dpy, cfg, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0
        )
        check(ctx != EGL14.EGL_NO_CONTEXT) { "eglCreateContext failed" }
        pbuf = EGL14.eglCreatePbufferSurface(
            dpy, cfg, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0
        )
        makeCurrent()

        val t = IntArray(1)
        GLES30.glGetIntegerv(GLES30.GL_MAX_TEXTURE_SIZE, t, 0)
        maxTex = t[0]

        progBase = program(Shaders.FULLSCREEN_VS, Shaders.BASE_FS)
        progAdjust = program(Shaders.FULLSCREEN_VS, Shaders.ADJUST_FS)
        progFinal = program(Shaders.FULLSCREEN_VS, Shaders.FINAL_FS)
        progDab = program(Shaders.DAB_VS, Shaders.DAB_FS)
        progComp = program(Shaders.FULLSCREEN_VS, Shaders.COMP_FS)

        val a = IntArray(1)
        GLES30.glGenVertexArrays(1, a, 0); vao = a[0]
        GLES30.glGenBuffers(1, a, 0); dabVbo = a[0]
        glReady = true
    }

    private fun makeCurrent() {
        val s = if (win != EGL14.EGL_NO_SURFACE) win else pbuf
        EGL14.eglMakeCurrent(dpy, s, s, ctx)
    }

    private fun resizeSurface(w: Int, h: Int) {
        if (!glReady || w <= 0 || h <= 0) return
        if (w == surfW && h == surfH && win != EGL14.EGL_NO_SURFACE) return
        EGL14.eglMakeCurrent(dpy, pbuf, pbuf, ctx)
        if (win != EGL14.EGL_NO_SURFACE) {
            EGL14.eglDestroySurface(dpy, win)
            win = EGL14.EGL_NO_SURFACE
        }
        val s = surface ?: return
        win = EGL14.eglCreateWindowSurface(dpy, cfg, s, intArrayOf(EGL14.EGL_NONE), 0)
        surfW = w
        surfH = h
        makeCurrent()
        allocViewTargets()
    }

    private fun releaseGl() {
        if (!glReady) return
        EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        if (win != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, win)
        if (pbuf != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, pbuf)
        EGL14.eglDestroyContext(dpy, ctx) // frees all GL objects
        EGL14.eglTerminate(dpy)
        win = EGL14.EGL_NO_SURFACE
        pbuf = EGL14.EGL_NO_SURFACE
        ctx = EGL14.EGL_NO_CONTEXT
        layers.clear()
        locCache.clear()
        stroke = null; tA = null; tB = null; tC = null
        imgTex = 0; zeroTex = 0; surfW = 0; surfH = 0
        glReady = false
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES30.glCreateShader(type)
        GLES30.glShaderSource(s, src)
        GLES30.glCompileShader(s)
        val ok = IntArray(1)
        GLES30.glGetShaderiv(s, GLES30.GL_COMPILE_STATUS, ok, 0)
        if (ok[0] == 0) {
            val log = GLES30.glGetShaderInfoLog(s)
            GLES30.glDeleteShader(s)
            throw RuntimeException("Shader compile failed: $log")
        }
        return s
    }

    private fun program(vs: String, fs: String): Int {
        val v = compile(GLES30.GL_VERTEX_SHADER, vs)
        val f = compile(GLES30.GL_FRAGMENT_SHADER, fs)
        val p = GLES30.glCreateProgram()
        GLES30.glAttachShader(p, v)
        GLES30.glAttachShader(p, f)
        GLES30.glLinkProgram(p)
        val ok = IntArray(1)
        GLES30.glGetProgramiv(p, GLES30.GL_LINK_STATUS, ok, 0)
        if (ok[0] == 0) {
            throw RuntimeException("Program link failed: ${GLES30.glGetProgramInfoLog(p)}")
        }
        GLES30.glDeleteShader(v)
        GLES30.glDeleteShader(f)
        return p
    }

    private fun loc(prog: Int, name: String): Int =
        locCache.getOrPut("$prog:$name") { GLES30.glGetUniformLocation(prog, name) }

    // =====================================================================
    // Textures / targets
    // =====================================================================
    private fun genTexture(minFilter: Int, magFilter: Int): Int {
        val t = IntArray(1)
        GLES30.glGenTextures(1, t, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, t[0])
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, minFilter)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, magFilter)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        return t[0]
    }

    private fun uploadImage(d: Decoded) {
        makeCurrent()
        if (imgTex != 0) GLES30.glDeleteTextures(1, intArrayOf(imgTex), 0)
        imgTex = genTexture(GLES30.GL_LINEAR_MIPMAP_LINEAR, GLES30.GL_LINEAR)

        val bmp = d.bitmap
        val w = bmp.width
        val h = bmp.height
        val buf = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder())
        if (bmp.rowBytes == w * 4) {
            bmp.copyPixelsToBuffer(buf)
        } else {
            val row = IntArray(w)
            for (y in 0 until h) {
                bmp.getPixels(row, 0, w, 0, y, w, 1)
                for (p in row) {
                    buf.put((p shr 16).toByte())
                    buf.put((p shr 8).toByte())
                    buf.put(p.toByte())
                    buf.put((p shr 24).toByte())
                }
            }
        }
        buf.position(0)
        // sRGB internal format: the GPU decodes to linear before filtering.
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_SRGB8_ALPHA8, w, h, 0,
            GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, buf
        )
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)

        imgW = d.fullW
        imgH = d.fullH
        maskW = w
        maskH = h
        bmp.recycle()
        allocMaskResources()
    }

    private fun makeTarget(
        w: Int, h: Int, internal: Int, format: Int, type: Int, filter: Int
    ): Target? {
        val tex = genTexture(filter, filter)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, internal, w, h, 0, format, type, null)
        val f = IntArray(1)
        GLES30.glGenFramebuffers(1, f, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, f[0])
        GLES30.glFramebufferTexture2D(
            GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, tex, 0
        )
        val t = Target(tex, f[0])
        if (GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER) != GLES30.GL_FRAMEBUFFER_COMPLETE) {
            delete(t)
            return null
        }
        return t
    }

    private fun delete(t: Target) {
        GLES30.glDeleteFramebuffers(1, intArrayOf(t.fbo), 0)
        GLES30.glDeleteTextures(1, intArrayOf(t.tex), 0)
    }

    private fun makeMaskTarget(half: Boolean): Target? =
        if (half) makeTarget(maskW, maskH, GLES30.GL_R16F, GLES30.GL_RED,
            GLES30.GL_HALF_FLOAT, GLES30.GL_LINEAR)
        else makeTarget(maskW, maskH, GLES30.GL_R8, GLES30.GL_RED,
            GLES30.GL_UNSIGNED_BYTE, GLES30.GL_LINEAR)

    /** New image: drop every brush layer, rebuild the stroke buffer. */
    private fun allocMaskResources() {
        layers.values.forEach { delete(it) }
        layers.clear()
        stroke?.let { delete(it) }

        maskHalf = true
        var s = makeMaskTarget(true)
        if (s == null) {
            Log.w(tag, "R16F unavailable; brush masks fall back to 8-bit")
            maskHalf = false
            s = makeMaskTarget(false)
        }
        stroke = checkNotNull(s) { "Cannot create mask render target" }
        clearTarget(stroke)
        strokeMode = 0
        strokeMaskId = null

        if (zeroTex == 0) {
            zeroTex = genTexture(GLES30.GL_NEAREST, GLES30.GL_NEAREST)
            val zero = ByteBuffer.allocateDirect(4)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R8, 1, 1, 0,
                GLES30.GL_RED, GLES30.GL_UNSIGNED_BYTE, zero
            )
        }
    }

    private fun layer(id: String): Target? {
        layers[id]?.let { return it }
        if (stroke == null) return null
        makeCurrent()
        val t = makeMaskTarget(maskHalf)
        if (t == null) {
            Log.e(tag, "Out of GPU memory for brush layer")
            return null
        }
        layers[id] = t
        clearTarget(t)
        return t
    }

    private fun allocViewTargets() {
        listOfNotNull(tA, tB, tC).forEach { delete(it) }
        fun half() = makeTarget(surfW, surfH, GLES30.GL_RGBA16F, GLES30.GL_RGBA,
            GLES30.GL_HALF_FLOAT, GLES30.GL_NEAREST)
        fun tenBit() = makeTarget(surfW, surfH, GLES30.GL_RGB10_A2, GLES30.GL_RGBA,
            GLES30.GL_UNSIGNED_INT_2_10_10_10_REV, GLES30.GL_NEAREST)
        tB = half()
        tA = half()
        tC = half()
        if (tA == null || tB == null || tC == null) {
            Log.w(tag, "RGBA16F targets unavailable; falling back to RGB10_A2 (expect some shadow banding)")
            listOfNotNull(tA, tB, tC).forEach { delete(it) }
            tB = tenBit()
            tA = tenBit()
            tC = tenBit()
        }
    }

    private fun clearTarget(t: Target?) {
        if (t == null) return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, t.fbo)
        GLES30.glViewport(0, 0, maskW, maskH)
        GLES30.glClearColor(0f, 0f, 0f, 0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    // =====================================================================
    // Brush
    // =====================================================================
    private fun drawDabs(data: FloatArray) {
        val s = stroke ?: return
        if (data.isEmpty()) return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, s.fbo)
        GLES30.glViewport(0, 0, maskW, maskH)
        GLES30.glEnable(GLES30.GL_BLEND)
        // S' = a + S * (1 - a): flow accumulates within the stroke.
        GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        GLES30.glUseProgram(progDab)
        GLES30.glUniform1f(loc(progDab, "uAspect"), maskW.toFloat() / maskH.toFloat())
        GLES30.glUniform1f(loc(progDab, "uFeather"), strokeFeather)

        val fb = ByteBuffer.allocateDirect(data.size * 4)
            .order(ByteOrder.nativeOrder()).asFloatBuffer()
        fb.put(data)
        fb.position(0)

        GLES30.glBindVertexArray(vao)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, dabVbo)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, data.size * 4, fb, GLES30.GL_STREAM_DRAW)
        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 4, GLES30.GL_FLOAT, false, 16, 0)
        GLES30.glVertexAttribDivisor(0, 1)
        GLES30.glDrawArraysInstanced(GLES30.GL_TRIANGLE_STRIP, 0, 4, data.size / 4)
        GLES30.glBindVertexArray(0)
        GLES30.glDisable(GLES30.GL_BLEND)
    }

    private fun compositeStroke() {
        val s = stroke ?: return
        val l = layers[strokeMaskId ?: return] ?: return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, l.fbo)
        GLES30.glViewport(0, 0, maskW, maskH)
        GLES30.glEnable(GLES30.GL_BLEND)
        if (strokeMode == 2) {
            GLES30.glBlendFunc(GLES30.GL_ZERO, GLES30.GL_ONE_MINUS_SRC_ALPHA) // erase
        } else {
            GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA) // add
        }
        GLES30.glUseProgram(progComp)
        bindTex(0, s.tex)
        GLES30.glUniform1i(loc(progComp, "uTex"), 0)
        GLES30.glUniform1f(loc(progComp, "uOpacity"), strokeOpacity)
        drawFullscreen()
        GLES30.glDisable(GLES30.GL_BLEND)
        clearTarget(s)
    }

    // =====================================================================
    // Render
    // =====================================================================
    private fun requestRender() {
        if (renderPending.compareAndSet(false, true)) {
            post {
                renderPending.set(false)
                draw()
            }
        }
    }

    private fun bindTex(unit: Int, tex: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tex)
    }

    private fun drawFullscreen() {
        GLES30.glBindVertexArray(vao)
        GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
        GLES30.glBindVertexArray(0)
    }

    private fun setViewUniforms(p: Int) {
        GLES30.glUniform2f(loc(p, "uViewport"), surfW.toFloat(), surfH.toFloat())
        GLES30.glUniform1f(loc(p, "uScale"), scale)
        GLES30.glUniform2f(loc(p, "uOffset"), offX, offY)
        GLES30.glUniform2f(loc(p, "uImageSize"), imgW.toFloat(), imgH.toFloat())
    }

    /** Binds a mask's brush layer + pending stroke and uploads its shapes. */
    private fun setMaskUniforms(p: Int, cs: CompSet) {
        bindTex(1, layers[cs.maskId]?.tex ?: zeroTex)
        bindTex(2, stroke?.tex ?: zeroTex)
        GLES30.glUniform1i(loc(p, "uBrush"), 1)
        GLES30.glUniform1i(loc(p, "uStroke"), 2)
        GLES30.glUniform1i(loc(p, "uCount"), cs.n)
        GLES30.glUniform1iv(loc(p, "uType"), 8, cs.type, 0)
        GLES30.glUniform1iv(loc(p, "uOp"), 8, cs.op, 0)
        GLES30.glUniform1iv(loc(p, "uInv"), 8, cs.inv, 0)
        GLES30.glUniform4fv(loc(p, "uP0"), 8, cs.p0, 0)
        GLES30.glUniform4fv(loc(p, "uP1"), 8, cs.p1, 0)
        val mode = if (cs.maskId == strokeMaskId) strokeMode else 0
        GLES30.glUniform1i(loc(p, "uStrokeMode"), mode)
        GLES30.glUniform1f(loc(p, "uStrokeOpacity"), strokeOpacity)
    }

    private fun draw() {
        if (!glReady || win == EGL14.EGL_NO_SURFACE || imgTex == 0) return
        val base = tB ?: return
        val a = tA ?: return
        val c = tC ?: return
        makeCurrent()
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glViewport(0, 0, surfW, surfH)

        // 1. image -> linear light
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, base.fbo)
        GLES30.glUseProgram(progBase)
        bindTex(0, imgTex)
        GLES30.glUniform1i(loc(progBase, "uImage"), 0)
        setViewUniforms(progBase)
        drawFullscreen()
        var current = base

        // 2. one pass per mask (skipped for before/after)
        if (!showOriginal) {
            for (m in sceneMasks) {
                val target = if (current === a) c else a
                GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.fbo)
                GLES30.glUseProgram(progAdjust)
                bindTex(0, current.tex)
                GLES30.glUniform1i(loc(progAdjust, "uIn"), 0)
                setViewUniforms(progAdjust)
                setMaskUniforms(progAdjust, m.comps)
                GLES30.glUniform1fv(loc(progAdjust, "uAdj"), 9, m.adj, 0)
                drawFullscreen()
                current = target
            }
        }

        // 3. to screen
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glUseProgram(progFinal)
        bindTex(0, current.tex)
        GLES30.glUniform1i(loc(progFinal, "uIn"), 0)
        setViewUniforms(progFinal)
        setMaskUniforms(progFinal, overlayComps)
        GLES30.glUniform1f(loc(progFinal, "uOverlay"), overlay)
        GLES30.glUniform1i(loc(progFinal, "uShowOverlay"), if (showOverlay && !showOriginal) 1 else 0)
        drawFullscreen()
        EGL14.eglSwapBuffers(dpy, win)
    }
}
