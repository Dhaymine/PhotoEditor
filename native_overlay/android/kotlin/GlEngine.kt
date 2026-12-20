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
import android.opengl.GLUtils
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
 * Android GPU engine (OpenGL ES 3.0+).
 *
 * All GL work runs on a single dedicated thread; every Dart call is posted
 * to it in order, so strokes and state changes are applied in the order sent.
 *
 * Phase 2 scope: decode -> RGBA8 sRGB texture (mipmapped), view transform,
 * analytic radial/linear masks, GPU brush layer (R16F, R8 fallback), red
 * overlay. Adjustments arrive in Phase 3.
 */
class GlEngine(private val registry: TextureRegistry) : MethodChannel.MethodCallHandler {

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

    private var progMain = 0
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
    private var layerTex = 0
    private var layerFbo = 0
    private var strokeTex = 0
    private var strokeFbo = 0

    private var scale = 1f
    private var offX = 0f
    private var offY = 0f
    private var ratio = 1f
    private var showOriginal = false

    private var nComp = 0
    private val cType = IntArray(8)
    private val cOp = IntArray(8)
    private val cInv = IntArray(8)
    private val cP0 = FloatArray(32)
    private val cP1 = FloatArray(32)
    private var overlay = 0.55f
    private var showOverlay = false

    private var strokeMode = 0
    private var strokeOpacity = 1f
    private var strokeFeather = 0.5f

    // =====================================================================
    // Channel
    // =====================================================================
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "openImage" -> openImage(call.argument<String>("path")!!, result)

            "resizeViewport" -> {
                val w = call.argument<Int>("w")!!
                val h = call.argument<Int>("h")!!
                entry?.surfaceTexture()?.setDefaultBufferSize(w, h)
                glh.post(safe { resizeSurface(w, h); requestRender() })
                result.success(null)
            }

            "setViewTransform" -> {
                val s = call.argument<Number>("scale")!!.toFloat()
                val ox = call.argument<Number>("offsetX")!!.toFloat()
                val oy = call.argument<Number>("offsetY")!!.toFloat()
                val vw = call.argument<Number>("viewportW")!!.toFloat()
                glh.post(safe {
                    ratio = if (vw > 0f && surfW > 0) surfW / vw else 1f
                    scale = s * ratio
                    offX = ox * ratio
                    offY = oy * ratio
                    requestRender()
                })
                result.success(null)
            }

            "setShowOriginal" -> {
                val v = call.argument<Boolean>("value") ?: false
                glh.post(safe { showOriginal = v; requestRender() })
                result.success(null)
            }

            "setMaskState" -> {
                @Suppress("UNCHECKED_CAST")
                val comps = (call.argument<List<Map<String, Any>>>("components") ?: emptyList())
                val ov = call.argument<Number>("overlay")!!.toFloat()
                val so = call.argument<Boolean>("showOverlay") ?: false
                glh.post(safe {
                    nComp = minOf(8, comps.size)
                    for (i in 0 until nComp) {
                        val c = comps[i]
                        cType[i] = (c["type"] as Number).toInt()
                        cOp[i] = (c["op"] as Number).toInt()
                        cInv[i] = (c["invert"] as Number).toInt()
                        val p0 = c["p0"] as List<*>
                        val p1 = c["p1"] as List<*>
                        for (j in 0 until 4) {
                            cP0[i * 4 + j] = (p0[j] as Number).toFloat()
                            cP1[i * 4 + j] = (p1[j] as Number).toFloat()
                        }
                    }
                    overlay = ov
                    showOverlay = so
                    requestRender()
                })
                result.success(null)
            }

            "beginStroke" -> {
                val erase = call.argument<Boolean>("erase") ?: false
                val op = call.argument<Number>("opacity")!!.toFloat()
                val fe = call.argument<Number>("feather")!!.toFloat()
                glh.post(safe {
                    strokeMode = if (erase) 2 else 1
                    strokeOpacity = op
                    strokeFeather = fe.coerceIn(0f, 1f)
                    clearTarget(strokeFbo, maskW, maskH)
                })
                result.success(null)
            }

            "addDabs" -> {
                val data = call.argument<FloatArray>("data")!!
                glh.post(safe { drawDabs(data); requestRender() })
                result.success(null)
            }

            "endStroke" -> {
                glh.post(safe {
                    compositeStroke()
                    strokeMode = 0
                    requestRender()
                })
                result.success(null)
            }

            "cancelStroke" -> {
                glh.post(safe {
                    clearTarget(strokeFbo, maskW, maskH)
                    strokeMode = 0
                    requestRender()
                })
                result.success(null)
            }

            "clearBrush" -> {
                glh.post(safe {
                    clearTarget(layerFbo, maskW, maskH)
                    clearTarget(strokeFbo, maskW, maskH)
                    strokeMode = 0
                    requestRender()
                })
                result.success(null)
            }

            "close" -> {
                glh.post(safe { releaseGl() })
                main.post {
                    entry?.release()
                    entry = null
                    surface?.release()
                    surface = null
                }
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun safe(block: () -> Unit) = Runnable {
        try {
            block()
        } catch (t: Throwable) {
            Log.e(tag, "GL task failed", t)
        }
    }

    private fun fail(result: MethodChannel.Result, code: String, t: Throwable) {
        Log.e(tag, code, t)
        main.post { result.error(code, t.message ?: t.toString(), null) }
    }

    // =====================================================================
    // Open image
    // =====================================================================
    private class Decoded(val bitmap: Bitmap, val fullW: Int, val fullH: Int)

    private fun openImage(path: String, result: MethodChannel.Result) {
        if (entry == null) {
            val e = registry.createSurfaceTexture()
            entry = e
            surface = Surface(e.surfaceTexture())
        }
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
                            val id = entry!!.id()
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
     * applies EXIF orientation. Wide-gamut sources are converted to sRGB for
     * now (gamut clipping) -- a documented Phase 2 limitation.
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
        // Header size may or may not include EXIF rotation: trust the decoded
        // bitmap's orientation and swap header dims if they disagree.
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
        check(EGL14.eglChooseConfig(dpy, attrs, 0, configs, 0, 1, n, 0) && n[0] > 0) { "no ES3 EGL config" }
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

        progMain = program(Shaders.FULLSCREEN_VS, Shaders.MAIN_FS)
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
    }

    private fun releaseGl() {
        if (!glReady) return
        EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        if (win != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, win)
        if (pbuf != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, pbuf)
        EGL14.eglDestroyContext(dpy, ctx)
        EGL14.eglTerminate(dpy)
        win = EGL14.EGL_NO_SURFACE; pbuf = EGL14.EGL_NO_SURFACE
        ctx = EGL14.EGL_NO_CONTEXT
        glReady = false; imgTex = 0; surfW = 0; surfH = 0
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
        if (ok[0] == 0) throw RuntimeException("Program link failed: ${GLES30.glGetProgramInfoLog(p)}")
        GLES30.glDeleteShader(v)
        GLES30.glDeleteShader(f)
        return p
    }

    private fun loc(prog: Int, name: String): Int =
        locCache.getOrPut("$prog:$name") { GLES30.glGetUniformLocation(prog, name) }

    // =====================================================================
    // Textures / targets
    // =====================================================================
    private fun uploadImage(d: Decoded) {
        makeCurrent()
        if (imgTex == 0) {
            val t = IntArray(1)
            GLES30.glGenTextures(1, t, 0)
            imgTex = t[0]
        }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, imgTex)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, d.bitmap, 0)
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)

        imgW = d.fullW
        imgH = d.fullH
        maskW = d.bitmap.width
        maskH = d.bitmap.height
        d.bitmap.recycle()
        allocMaskTargets()
    }

    /** Returns [tex, fbo]. Tries R16F, then falls back to R8. */
    private fun makeTarget(w: Int, h: Int, half: Boolean): IntArray? {
        val t = IntArray(1)
        GLES30.glGenTextures(1, t, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, t[0])
        if (half) {
            GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R16F, w, h, 0,
                GLES30.GL_RED, GLES30.GL_HALF_FLOAT, null)
        } else {
            GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R8, w, h, 0,
                GLES30.GL_RED, GLES30.GL_UNSIGNED_BYTE, null)
        }
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        val f = IntArray(1)
        GLES30.glGenFramebuffers(1, f, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, f[0])
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0,
            GLES30.GL_TEXTURE_2D, t[0], 0)
        val ok = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER) == GLES30.GL_FRAMEBUFFER_COMPLETE
        if (!ok) {
            GLES30.glDeleteFramebuffers(1, f, 0)
            GLES30.glDeleteTextures(1, t, 0)
            return null
        }
        return intArrayOf(t[0], f[0])
    }

    private fun allocMaskTargets() {
        if (layerTex != 0) {
            GLES30.glDeleteTextures(2, intArrayOf(layerTex, strokeTex), 0)
            GLES30.glDeleteFramebuffers(2, intArrayOf(layerFbo, strokeFbo), 0)
        }
        var half = true
        var a = makeTarget(maskW, maskH, true)
        var b = if (a != null) makeTarget(maskW, maskH, true) else null
        if (a == null || b == null) {
            Log.w(tag, "R16F render target unavailable; falling back to R8 mask (8-bit brush precision)")
            half = false
            a = makeTarget(maskW, maskH, false)
            b = makeTarget(maskW, maskH, false)
        }
        check(a != null && b != null) { "Cannot create mask render targets" }
        layerTex = a[0]; layerFbo = a[1]
        strokeTex = b[0]; strokeFbo = b[1]
        Log.i(tag, "mask targets ${maskW}x$maskH half=$half")
        clearTarget(layerFbo, maskW, maskH)
        clearTarget(strokeFbo, maskW, maskH)
        strokeMode = 0
    }

    private fun clearTarget(fbo: Int, w: Int, h: Int) {
        if (fbo == 0) return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fbo)
        GLES30.glViewport(0, 0, w, h)
        GLES30.glClearColor(0f, 0f, 0f, 0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    // =====================================================================
    // Brush
    // =====================================================================
    private fun drawDabs(data: FloatArray) {
        if (strokeFbo == 0 || data.isEmpty()) return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, strokeFbo)
        GLES30.glViewport(0, 0, maskW, maskH)
        GLES30.glEnable(GLES30.GL_BLEND)
        // S' = a + S * (1 - a): flow accumulates within the stroke.
        GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        GLES30.glUseProgram(progDab)
        GLES30.glUniform1f(loc(progDab, "uAspect"), maskW.toFloat() / maskH.toFloat())
        GLES30.glUniform1f(loc(progDab, "uFeather"), strokeFeather)

        val bb = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder())
        val fb = bb.asFloatBuffer()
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
        if (layerFbo == 0) return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, layerFbo)
        GLES30.glViewport(0, 0, maskW, maskH)
        GLES30.glEnable(GLES30.GL_BLEND)
        if (strokeMode == 2) {
            // erase: L' = L * (1 - o*S)
            GLES30.glBlendFunc(GLES30.GL_ZERO, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        } else {
            // add: L' = L + (1 - L) * o*S
            GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        }
        GLES30.glUseProgram(progComp)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, strokeTex)
        GLES30.glUniform1i(loc(progComp, "uTex"), 0)
        GLES30.glUniform1f(loc(progComp, "uOpacity"), strokeOpacity)
        GLES30.glBindVertexArray(vao)
        GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
        GLES30.glBindVertexArray(0)
        GLES30.glDisable(GLES30.GL_BLEND)
        clearTarget(strokeFbo, maskW, maskH)
    }

    // =====================================================================
    // Render
    // =====================================================================
    private fun requestRender() {
        if (renderPending.compareAndSet(false, true)) {
            glh.post(safe { renderPending.set(false); draw() })
        }
    }

    private fun draw() {
        if (!glReady || win == EGL14.EGL_NO_SURFACE || imgTex == 0) return
        makeCurrent()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glViewport(0, 0, surfW, surfH)
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glUseProgram(progMain)

        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, imgTex)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, layerTex)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE2)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, strokeTex)

        val p = progMain
        GLES30.glUniform1i(loc(p, "uImage"), 0)
        GLES30.glUniform1i(loc(p, "uBrush"), 1)
        GLES30.glUniform1i(loc(p, "uStroke"), 2)
        GLES30.glUniform2f(loc(p, "uViewport"), surfW.toFloat(), surfH.toFloat())
        GLES30.glUniform1f(loc(p, "uScale"), scale)
        GLES30.glUniform2f(loc(p, "uOffset"), offX, offY)
        GLES30.glUniform2f(loc(p, "uImageSize"), imgW.toFloat(), imgH.toFloat())
        GLES30.glUniform1i(loc(p, "uCount"), nComp)
        GLES30.glUniform1iv(loc(p, "uType"), 8, cType, 0)
        GLES30.glUniform1iv(loc(p, "uOp"), 8, cOp, 0)
        GLES30.glUniform1iv(loc(p, "uInv"), 8, cInv, 0)
        GLES30.glUniform4fv(loc(p, "uP0"), 8, cP0, 0)
        GLES30.glUniform4fv(loc(p, "uP1"), 8, cP1, 0)
        GLES30.glUniform1f(loc(p, "uOverlay"), overlay)
        GLES30.glUniform1i(loc(p, "uShowOverlay"), if (showOverlay) 1 else 0)
        GLES30.glUniform1i(loc(p, "uShowOriginal"), if (showOriginal) 1 else 0)
        GLES30.glUniform1i(loc(p, "uStrokeMode"), strokeMode)
        GLES30.glUniform1f(loc(p, "uStrokeOpacity"), strokeOpacity)

        GLES30.glBindVertexArray(vao)
        GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
        GLES30.glBindVertexArray(0)
        EGL14.eglSwapBuffers(dpy, win)
    }
}
