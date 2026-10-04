// リキッドガラスの屈折(後ろの景色を、ふちの近くでレンズのように内側へ曲げる)。
// BackdropFilter の ImageFilter.shader で使う(Impeller のみ)。座標は画面全体の物理ピクセル。
#version 460 core
precision mediump float;

#include <flutter/runtime_effect.glsl>

// 0-1: エンジンが入れる、入力の大きさ。
uniform vec2 uSize;
// 2-5: ガラスの位置と大きさ(画面の物理ピクセル)。
uniform vec4 uRect;
// 6-9: 角丸の半径、ふちの厚み(屈折が起きる幅)、色ずれの強さ、ふちの明るさ。
uniform vec4 uParams;

uniform sampler2D uTexture;

out vec4 fragColor;

float sdRoundBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + vec2(r);
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec4 sampleAt(vec2 coord) {
  vec2 uv = coord / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uTexture, uv);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 hs = uRect.zw * 0.5;
  vec2 p = frag - (uRect.xy + hs);
  float r = min(uParams.x, min(hs.x, hs.y));
  float d = sdRoundBox(p, hs, r);
  float thickness = max(uParams.y, 1.0);
  // 0 = 内側の奥、1 = ふち。
  float edge = clamp(1.0 + d / thickness, 0.0, 1.0);
  float bend = edge * edge;
  vec2 n = vec2(
      sdRoundBox(p + vec2(1.0, 0.0), hs, r) - sdRoundBox(p - vec2(1.0, 0.0), hs, r),
      sdRoundBox(p + vec2(0.0, 1.0), hs, r) - sdRoundBox(p - vec2(0.0, 1.0), hs, r));
  float len = length(n);
  n = len > 0.0001 ? n / len : vec2(0.0);
  vec2 offset = -n * bend * thickness * 1.1;
  float ab = uParams.z * bend;
  vec4 c;
  c.r = sampleAt(frag + offset * (1.0 + ab)).r;
  c.g = sampleAt(frag + offset).g;
  c.b = sampleAt(frag + offset * (1.0 - ab)).b;
  c.a = 1.0;
  c.rgb = min(c.rgb + vec3(uParams.w * bend), vec3(1.0));
  fragColor = c;
}
