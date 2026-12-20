package __PKG__

/**
 * GLSL ES 3.00. The mask math MUST match lib/core/masks/mask_math.dart
 * (the CPU reference that the unit tests pin).
 */
object Shaders {

    /** Fullscreen triangle; no vertex buffers. */
    val FULLSCREEN_VS = """#version 300 es
out vec2 vUv;
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    vUv = p;
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
"""

    val MAIN_FS = """#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;

uniform sampler2D uImage;
uniform sampler2D uBrush;
uniform sampler2D uStroke;

uniform vec2  uViewport;   // physical px
uniform float uScale;      // physical px per source px
uniform vec2  uOffset;     // physical px, image top-left
uniform vec2  uImageSize;  // full-res oriented px

uniform int   uCount;
uniform int   uType[8];
uniform int   uOp[8];
uniform int   uInv[8];
uniform vec4  uP0[8];
uniform vec4  uP1[8];

uniform float uOverlay;
uniform int   uShowOverlay;
uniform int   uShowOriginal;
uniform int   uStrokeMode;    // 0 none, 1 add, 2 erase
uniform float uStrokeOpacity;

out vec4 fragColor;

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

void main() {
    vec2 vPos = vec2(gl_FragCoord.x, uViewport.y - gl_FragCoord.y);
    vec2 uv = ((vPos - uOffset) / uScale) / uImageSize;
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
        fragColor = vec4(vec3(0.055), 1.0);
        return;
    }
    vec3 col = texture(uImage, uv).rgb;
    if (uShowOverlay == 1 && uShowOriginal == 0) {
        col = mix(col, vec3(1.0, 0.0, 0.0), maskAt(uv) * uOverlay);
    }
    fragColor = vec4(col, 1.0);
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

    /** Composites the stroke buffer into the committed layer. */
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
