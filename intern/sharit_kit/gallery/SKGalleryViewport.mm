/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 */

#import "SKGalleryViewport.h"

#import <QuartzCore/QuartzCore.h>

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* A full-screen triangle and a ray-marched scene: floor grid, sphere, box, torus. */
static NSString *const k_shader_source = @R"MSL(
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut vp_vertex(uint vid [[vertex_id]])
{
  float2 p = float2((vid << 1) & 2, vid & 2);
  VOut o;
  o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
  o.uv = float2(p.x, 1.0 - p.y);
  return o;
}

struct Params { float time; float aspect; int bright; int heavy; };

static float sd_box(float3 p, float3 b) { float3 q = abs(p) - b; return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0); }
static float sd_torus(float3 p, float2 t) { float2 q = float2(length(p.xz) - t.x, p.y); return length(q) - t.y; }

static float2 scene(float3 p, int heavy)
{
  float2 r = float2(p.y + 1.0, 0.0); /* floor */
  float s = length(p - float3(0.0, 0.0, 0.0)) - 1.0;
  if (s < r.x) r = float2(s, 1.0);
  float b = sd_box(p - float3(2.6, -0.3, 0.4), float3(0.7)) - 0.05;
  if (b < r.x) r = float2(b, 2.0);
  float t = sd_torus(p - float3(-2.5, -0.55, -0.6), float2(0.8, 0.28));
  if (t < r.x) r = float2(t, 3.0);
  if (heavy != 0) {
    for (int i = 0; i < 12; i++) {
      float a = float(i) * 0.5236;
      float3 c = float3(cos(a) * 5.0, -0.6 + 0.15 * sin(a * 3.0), sin(a) * 5.0);
      float k = length(p - c) - 0.4;
      if (k < r.x) r = float2(k, 4.0);
    }
  }
  return r;
}

static float3 normal_at(float3 p, int heavy)
{
  const float e = 0.001;
  return normalize(float3(scene(p + float3(e, 0, 0), heavy).x - scene(p - float3(e, 0, 0), heavy).x,
                          scene(p + float3(0, e, 0), heavy).x - scene(p - float3(0, e, 0), heavy).x,
                          scene(p + float3(0, 0, e), heavy).x - scene(p - float3(0, 0, e), heavy).x));
}

fragment float4 vp_fragment(VOut in [[stage_in]], constant Params &P [[buffer(0)]])
{
  float2 uv = in.uv * 2.0 - 1.0;
  uv.x *= P.aspect;
  float a = P.time * 0.25;
  float3 ro = float3(sin(a) * 7.0, 2.6 + sin(P.time * 0.3) * 0.6, cos(a) * 7.0);
  float3 fw = normalize(-ro);
  float3 rt = normalize(cross(float3(0, 1, 0), fw));
  float3 up = cross(fw, rt);
  float3 rd = normalize(fw * 1.8 + rt * uv.x + up * -uv.y);

  float3 top = P.bright ? float3(0.86, 0.88, 0.92) : float3(0.282, 0.282, 0.298);
  float3 bot = P.bright ? float3(0.62, 0.66, 0.72) : float3(0.149, 0.149, 0.161);
  float3 col = mix(top, bot, in.uv.y);

  float t = 0.0; float2 h = float2(1.0, -1.0);
  for (int i = 0; i < 96; i++) {
    h = scene(ro + rd * t, P.heavy);
    if (h.x < 0.001 || t > 40.0) break;
    t += h.x;
  }
  if (t < 40.0) {
    float3 p = ro + rd * t;
    float3 n = normal_at(p, P.heavy);
    float3 l = normalize(float3(0.6, 0.9, 0.4));
    float dif = max(dot(n, l), 0.0);
    float amb = 0.35 + 0.25 * n.y;
    float3 base;
    if (h.y < 0.5) {
      /* Blender-like grid floor. */
      float2 g = abs(fract(p.xz) - 0.5);
      float line = smoothstep(0.48, 0.5, max(g.x, g.y));
      float axis_x = 1.0 - smoothstep(0.0, 0.03, abs(p.z));
      float axis_z = 1.0 - smoothstep(0.0, 0.03, abs(p.x));
      base = mix(col, col * 1.25 + 0.03, line * exp(-t * 0.05));
      base = mix(base, float3(0.9, 0.2, 0.32), axis_x * 0.8);
      base = mix(base, float3(0.55, 0.86, 0.0), axis_z * 0.8);
      col = base;
    } else {
      base = (h.y < 1.5) ? float3(0.8, 0.8, 0.8) : (h.y < 2.5) ? float3(0.95, 0.55, 0.15) :
             (h.y < 3.5) ? float3(0.3, 0.55, 0.95) : float3(0.75, 0.3, 0.8);
      float sh = 1.0;
      if (P.heavy != 0) {
        float st = 0.02;
        for (int k = 0; k < 32; k++) {
          float d = scene(p + l * st, P.heavy).x;
          sh = min(sh, 8.0 * d / st);
          st += clamp(d, 0.02, 0.5);
          if (sh < 0.01 || st > 10.0) break;
        }
        sh = clamp(sh, 0.0, 1.0);
      }
      col = base * (amb + dif * 0.75 * sh);
      float rim = pow(1.0 - max(dot(n, -rd), 0.0), 3.0);
      col += rim * 0.15;
    }
  }
  return float4(col, 1.0);
}
)MSL";

typedef struct {
  float time;
  float aspect;
  int bright;
  int heavy;
} SKViewportParams;

@interface SKGalleryViewport () <MTKViewDelegate>
@end

@implementation SKGalleryViewport {
  id<MTLCommandQueue> _queue;
  id<MTLRenderPipelineState> _pipeline;
  CFTimeInterval _start;
  CFTimeInterval _paused_time;
  /* Rolling present intervals (ms) and GPU times. */
  double _intervals[256];
  double _gpu[256];
  NSUInteger _count;
  NSUInteger _head;
  CFTimeInterval _last_present;
  double _last_gpu_ms;
  NSLock *_lock;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  if (!(self = [super initWithFrame:frame device:device])) {
    return nil;
  }
  _lock = [[NSLock alloc] init];
  _moving = YES;
  self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
  self.preferredFramesPerSecond = 120;
  self.delegate = self;
  _queue = [device newCommandQueue];

  NSError *error = nil;
  id<MTLLibrary> library = [device newLibraryWithSource:k_shader_source options:nil error:&error];
  if (library == nil) {
    NSLog(@"gallery viewport: shader failed: %@", error);
    return self;
  }
  MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
  desc.vertexFunction = [library newFunctionWithName:@"vp_vertex"];
  desc.fragmentFunction = [library newFunctionWithName:@"vp_fragment"];
  desc.colorAttachments[0].pixelFormat = self.colorPixelFormat;
  _pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  if (_pipeline == nil) {
    NSLog(@"gallery viewport: pipeline failed: %@", error);
  }
  _start = CACurrentMediaTime();
  self.isAccessibilityElement = YES;
  self.accessibilityLabel = @"Moving 3D viewport stand-in";
  self.accessibilityTraits = UIAccessibilityTraitImage;
  return self;
}

- (void)setMoving:(BOOL)moving
{
  if (_moving == moving) {
    return;
  }
  const CFTimeInterval now = CACurrentMediaTime();
  if (!moving) {
    _paused_time = now - _start;
  }
  else {
    _start = now - _paused_time;
  }
  _moving = moving;
}

- (void)resetStatistics
{
  [_lock lock];
  _count = 0;
  _head = 0;
  _missedFrames = 0;
  _presentedFrames = 0;
  _last_present = 0.0;
  [_lock unlock];
}

- (void)sk_recordInterval:(double)interval_ms gpu:(double)gpu_ms
{
  [_lock lock];
  _intervals[_head] = interval_ms;
  _gpu[_head] = gpu_ms;
  _head = (_head + 1) % 256;
  _count = MIN(_count + 1, (NSUInteger)256);
  [_lock unlock];
}

- (double)averagePresentIntervalMs
{
  [_lock lock];
  double sum = 0.0;
  for (NSUInteger i = 0; i < _count; i++) {
    sum += _intervals[i];
  }
  const double r = _count ? sum / _count : 0.0;
  [_lock unlock];
  return r;
}

- (double)worstPresentIntervalMs
{
  [_lock lock];
  double worst = 0.0;
  for (NSUInteger i = 0; i < _count; i++) {
    worst = MAX(worst, _intervals[i]);
  }
  [_lock unlock];
  return worst;
}

- (double)averageGPUTimeMs
{
  [_lock lock];
  double sum = 0.0;
  for (NSUInteger i = 0; i < _count; i++) {
    sum += _gpu[i];
  }
  const double r = _count ? sum / _count : 0.0;
  [_lock unlock];
  return r;
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size
{
}

- (void)drawInMTKView:(MTKView *)view
{
  if (_pipeline == nil) {
    return;
  }
  MTLRenderPassDescriptor *pass = view.currentRenderPassDescriptor;
  id<CAMetalDrawable> drawable = view.currentDrawable;
  if (pass == nil || drawable == nil) {
    return;
  }
  pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;

  const CGSize size = view.drawableSize;
  SKViewportParams params;
  params.time = (float)(_moving ? CACurrentMediaTime() - _start : _paused_time);
  params.aspect = (float)(size.width / MAX(1.0, size.height));
  params.bright = (_look == SKViewportLookBright) ? 1 : 0;
  params.heavy = _heavy ? 1 : 0;

  id<MTLCommandBuffer> cmd = [_queue commandBuffer];
  id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
  [enc setRenderPipelineState:_pipeline];
  [enc setFragmentBytes:&params length:sizeof(params) atIndex:0];
  [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [enc endEncoding];

  __weak SKGalleryViewport *weak_self = self;
  const double budget_ms = 1000.0 / MAX(1, self.window.windowScene.screen.maximumFramesPerSecond);
#if TARGET_OS_SIMULATOR
  /* The Simulator's Metal has no presented handler: time the draw calls instead. */
  {
    const CFTimeInterval now = CACurrentMediaTime();
    [_lock lock];
    const CFTimeInterval last = _last_present;
    _last_present = now;
    _presentedFrames++;
    const double interval = last > 0.0 ? (now - last) * 1000.0 : 0.0;
    if (interval > budget_ms * 1.5) {
      _missedFrames++;
    }
    const double gpu = _last_gpu_ms;
    [_lock unlock];
    if (interval > 0.0) {
      [self sk_recordInterval:interval gpu:gpu];
    }
  }
#else
  [drawable addPresentedHandler:^(id<MTLDrawable> d) {
    SKGalleryViewport *me = weak_self;
    if (me == nil || d.presentedTime <= 0.0) {
      return;
    }
    [me->_lock lock];
    const CFTimeInterval last = me->_last_present;
    me->_last_present = d.presentedTime;
    me->_presentedFrames++;
    const double interval = last > 0.0 ? (d.presentedTime - last) * 1000.0 : 0.0;
    if (interval > budget_ms * 1.5) {
      me->_missedFrames++;
    }
    const double gpu = me->_last_gpu_ms;
    [me->_lock unlock];
    if (interval > 0.0) {
      [me sk_recordInterval:interval gpu:gpu];
    }
  }];
#endif
  [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
    SKGalleryViewport *me = weak_self;
    if (me == nil) {
      return;
    }
    const double gpu = (buffer.GPUEndTime - buffer.GPUStartTime) * 1000.0;
    [me->_lock lock];
    me->_last_gpu_ms = gpu;
    [me->_lock unlock];
  }];
  [cmd presentDrawable:drawable];
  [cmd commit];
}

@end
