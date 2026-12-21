package __PKG__

/**
 * GLSL ES 3.00. The math MUST match the Dart references that the unit tests
 * pin: lib/core/masks/mask_math.dart and lib/core/masks/adjust_math.dart.
 *
 * Pipeline per frame (all at viewport resolution, RGBA16F linear light):
 *   BASE   : image (sRGB texture, decoded to linear by hardware) -> target B
 *   ADJUST : one pass per mask:  out = mix(in, adjust(in), maskValue)
 *   FINAL  : linear -> sRGB, red overlay (display only), dither -> screen
 */
object Shaders {

    val FULLSCREEN_VS = """#version 300 es
out vec2 vUv;
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    vUv = p;
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
"""

    private const val HEADER = """#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
"""

    private const val COLOR_LIB = """
const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);
float oetf(float y) {
    y = max(y, 0.0);
    return y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1.0 / 2.4) - 0.055;
}
float eotf(float t) {
    t = max(t, 0.0);
    return t <= 0.04045 ? t / 12.92 : pow((t + 0.055) / 1.055, 2.4);
}
"""

    private const val VIEW_LIB = """
uniform vec2  uViewport;   // physical px
uniform float uScale;      // physical px per source px
uniform vec2  uOffset;     // physical px, image top-left
uniform vec2  uImageSize;  // full-res oriented px

vec2 imageUv() {
    vec2 vPos = vec2(gl_FragCoord.x, uViewport.y - gl_FragCoord.y);
    return ((vPos - uOffset) / uScale) / uImageSize;
}
"""

    private const val MASK_LIB = """
uniform sampler2D uBrush;
uniform sampler2D uStroke;
uniform int   uCount;
uniform int   uType[8];
uniform int   uOp[8];
uniform int   uInv[8];
uniform vec4  uP0[8];
uniform vec4  uP1[8];
uniform int   uStrokeMode;    // 0 none, 1 add, 2 erase
uniform float uStrokeOpacity;

float softEdge(float e, float f) {
    float lo = 1.0 - max(f, 1e-3);
    return 1.0 - smoothstep(lo, 1.0, e);
}

float brushAt(vec2 uv) {
    float l = texture(uBrush, uv).r;
    if (uStrokeMode == 1) {
        float s = texture(uStroke, uv).r * uStrokeOpacity;
        l = l + (1.0 - l) * s;
    } else if (uStrokeMode == 2) {
        float s = texture(uStroke, uv).r * uStrokeOpacity;
        l = l * (1.0 - s);
    }
    return l;
}

float maskAt(vec2 uv) {
    vec2 k = vec2(1.0, uImageSize.y / uImageSize.x);
    float acc = 0.0;
    for (int i = 0; i < 8; i++) {
        if (i >= uCount) break;
        int t = uType[i];
        vec4 a = uP0[i];
        vec4 b = uP1[i];
        float c = 0.0;
        if (t == 1) {
            vec2 d = (uv - a.xy) * k;
            float cs = cos(b.x), sn = sin(b.x);
            vec2 r = vec2(cs * d.x + sn * d.y, -sn * d.x + cs * d.y);
            float e = length(r / max(a.zw, vec2(1e-5)));
            c = softEdge(e, clamp(b.y, 0.0, 1.0));
        } else if (t == 2) {
            vec2 dir = (a.zw - a.xy) * k;
            float len2 = max(dot(dir, dir), 1e-10);
            float tt = dot((uv - a.xy) * k, dir) / len2;
            c = softEdge(tt, clamp(b.x, 0.0, 1.0));
        } else if (t == 3) {
            c = brushAt(uv);
        }
        if (uInv[i] == 1) c = 1.0 - c;
        int op = uOp[i];
        if (op == 0) acc = acc + c - acc * c;
        else if (op == 1) acc = acc * (1.0 - c);
        else acc = acc * c;
    }
    return clamp(acc, 0.0, 1.0);
}
"""

    private const val ADJUST_LIB = """
// uAdj: exposure(EV), brightness, contrast, highlights, shadows, whites,
//       blacks, blackPoint, saturation
uniform float uAdj[9];

float tone(float t) {
    float bp = uAdj[7] * 0.15;
    t = (t - bp) / (1.0 - bp);
    if (t > 0.0) t = pow(t, exp2(-uAdj[1] * 0.8));
    if (t > 0.0 && t < 1.0) {
        float k = exp2(uAdj[2]);
        t = t < 0.5 ? 0.5 * pow(2.0 * t, k)
                    : 1.0 - 0.5 * pow(2.0 * (1.0 - t), k);
    }
    float ws = 1.0 - smoothstep(0.0, 0.5, t);
    float wh = smoothstep(0.5, 1.0, t);
    float wb = 1.0 - smoothstep(0.0, 0.25, t);
    float ww = smoothstep(0.75, 1.0, t);
    return t + 0.20 * uAdj[4] * ws + 0.22 * uAdj[3] * wh
             + 0.08 * uAdj[6] * wb + 0.07 * uAdj[5] * ww;
}

vec3 cbrt3(vec3 x) { return sign(x) * pow(abs(x), vec3(1.0 / 3.0)); }

vec3 toOklab(vec3 c) {
    vec3 lms = vec3(
        0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b,
        0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b,
        0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b);
    vec3 q = cbrt3(lms);
    return vec3(
        0.2104542553 * q.x + 0.7936177850 * q.y - 0.0040720468 * q.z,
        1.9779984951 * q.x - 2.4285922050 * q.y + 0.4505937099 * q.z,
        0.0259040371 * q.x + 0.7827717662 * q.y - 0.8086757660 * q.z);
}

vec3 fromOklab(vec3 o) {
    float l_ = o.x + 0.3963377774 * o.y + 0.2158037573 * o.z;
    float m_ = o.x - 0.1055613458 * o.y - 0.0638541728 * o.z;
    float s_ = o.x - 0.0894841775 * o.y - 1.2914855480 * o.z;
    float l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_;
    return vec3(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

vec3 adjustColor(vec3 c) {
    c *= exp2(uAdj[0]);
    float y = dot(c, LUMA);
    float y2 = eotf(tone(oetf(y)));
    float e = 1e-3;
    float r = (y2 + e) / (y + e);
    c = max(c * r + vec3(y2 - y * r), vec3(0.0));
    if (uAdj[8] != 0.0) {
        vec3 lab = toOklab(c);
        lab.yz *= 1.0 + uAdj[8];
        c = max(fromOklab(lab), vec3(0.0));
    }
    return c;
}
"""

    /** Image -> linear light at viewport resolution. alpha 0 = outside image. */
    val BASE_FS = HEADER + VIEW_LIB + """
uniform sampler2D uImage;
out vec4 fragColor;
void main() {
    vec2 uv = imageUv();
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
        fragColor = vec4(0.0);
        return;
    }
    fragColor = vec4(texture(uImage, uv).rgb, 1.0);
}
"""

    /** One mask: out = mix(in, adjust(in), maskValue). m == 0 is an exact copy. */
    val ADJUST_FS = HEADER + COLOR_LIB + VIEW_LIB + MASK_LIB + ADJUST_LIB + """
uniform sampler2D uIn;
out vec4 fragColor;
void main() {
    vec4 src = texelFetch(uIn, ivec2(gl_FragCoord.xy), 0);
    if (src.a < 0.5) { fragColor = src; return; }
    float m = maskAt(imageUv());
    if (m <= 0.0) { fragColor = src; return; }
    vec3 adj = adjustColor(src.rgb);
    fragColor = vec4(mix(src.rgb, adj, m), src.a);
}
"""

    /** linear -> sRGB, overlay, dither. */
    val FINAL_FS = HEADER + COLOR_LIB + VIEW_LIB + MASK_LIB + """
uniform sampler2D uIn;
uniform float uOverlay;
uniform int   uShowOverlay;
out vec4 fragColor;

float hash(vec2 p) {
    return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void main() {
    vec4 src = texelFetch(uIn, ivec2(gl_FragCoord.xy), 0);
    if (src.a < 0.5) { fragColor = vec4(vec3(0.055), 1.0); return; }
    vec3 enc = clamp(vec3(oetf(src.r), oetf(src.g), oetf(src.b)), 0.0, 1.0);
    if (uShowOverlay == 1) {
        enc = mix(enc, vec3(1.0, 0.0, 0.0), maskAt(imageUv()) * uOverlay);
    }
    // Triangular dither (+-1 LSB) to avoid banding in 8-bit output.
    float n = hash(gl_FragCoord.xy) + hash(gl_FragCoord.xy + 17.0) - 1.0;
    fragColor = vec4(enc + n / 255.0, 1.0);
}
"""

    /** One instanced quad per dab, drawn into the stroke buffer. */
    val DAB_VS = """#version 300 es
layout(location = 0) in vec4 aDab;   // cx, cy, radius(width units), alpha
uniform float uAspect;               // mask width / height
out vec2 vCorner;
out float vAlpha;
void main() {
    vec2 c[4] = vec2[4](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(-1.0, 1.0), vec2(1.0, 1.0));
    vec2 corner = c[gl_VertexID];
    vec2 uv = aDab.xy + corner * vec2(aDab.z, aDab.z * uAspect);
    gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
    vCorner = corner;
    vAlpha = aDab.w;
}
"""

    val DAB_FS = """#version 300 es
precision highp float;
in vec2 vCorner;
in float vAlpha;
uniform float uFeather;
out vec4 fragColor;
void main() {
    float e = length(vCorner);
    float fw = fwidth(e) * 1.5;
    float lo = 1.0 - max(uFeather, max(fw, 1e-3));
    float a = (1.0 - smoothstep(lo, 1.0, e)) * vAlpha;
    fragColor = vec4(a);
}
"""

    /** Composites the stroke buffer into a mask's committed brush layer. */
    val COMP_FS = """#version 300 es
precision highp float;
precision highp sampler2D;
in vec2 vUv;
uniform sampler2D uTex;
uniform float uOpacity;
out vec4 fragColor;
void main() {
    fragColor = vec4(texture(uTex, vUv).r * uOpacity);
}
"""
}
