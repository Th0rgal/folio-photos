#include "lean_ui.h"
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static lean_obj_res io_err(const char *msg) {
  return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(msg)));
}

/* Offsets, widths and pitches in pixels. Validate without overflowing. */
static int fits_rows(size_t len, size_t off, size_t pitch, size_t w, size_t h) {
  return h && w && pitch >= w && off <= len && w <= len-off && h-1 <= (len-off-w)/pitch;
}
lean_obj_res lean_ui_blit_glyph(lean_obj_arg fb, b_lean_obj_arg atlas, size_t dst, size_t src,
    size_t stride, size_t pitch, size_t w, size_t h, uint32_t color, uint8_t colored) {
  if (!fits_rows(lean_sarray_size(fb)/4,dst,stride,w,h) ||
      !fits_rows(lean_sarray_size(atlas)/4,src,pitch,w,h)) return fb;
  fb = lean_sarray_ensure_exclusive(fb);
  for (size_t y=0; y<h; ++y) {
    uint8_t *d = lean_sarray_cptr(fb) + 4*(dst+y*stride);
    const uint8_t *s = lean_sarray_cptr(atlas) + 4*(src+y*pitch);
    for (size_t x=0; x<w; ++x,d+=4,s+=4) {
      unsigned a = (s[3]*(color & 255)+127)/255;
      if (!a) continue;
      for (unsigned i=0; i<3; ++i) {
        unsigned v = colored ? ((s[i]*(color & 255)+127)/255 + (d[i]*(255-a)+127)/255)
                             : ((((color >> (24-8*i)) & 255)*a + d[i]*(255-a)+127)/255);
        d[i] = v > 255 ? 255 : v;
      }
      unsigned oa = a + (d[3]*(255-a)+127)/255; d[3] = oa > 255 ? 255 : oa;
    }
  }
  return fb;
}

/* Full-coverage interior of a clipped box. Edges still use signed distance coverage. */
lean_obj_res lean_ui_blend_rect(lean_obj_arg fb, size_t off, size_t pitch, size_t w, size_t h, uint32_t color) {
  unsigned alpha = color & 255, inv = 255-alpha;
  if (!alpha || !fits_rows(lean_sarray_size(fb)/4,off,pitch,w,h)) return fb;
  unsigned red = (color>>24)*alpha, green = ((color>>16)&255)*alpha, blue = ((color>>8)&255)*alpha;
  fb = lean_sarray_ensure_exclusive(fb);
  for (size_t y=0; y<h; ++y) {
    uint8_t *d = lean_sarray_cptr(fb) + 4*(off+y*pitch);
    for (size_t x=0; x<w; ++x,d+=4) {
      d[0]=(red+d[0]*inv+127)/255; d[1]=(green+d[1]*inv+127)/255;
      d[2]=(blue+d[2]*inv+127)/255; d[3]=alpha+(d[3]*inv+127)/255;
    }
  }
  return fb;
}

lean_obj_res lean_ui_scroll_rows(lean_obj_arg fb, size_t off, size_t stride, size_t w,
                                size_t h, size_t shift) {
  size_t len = lean_sarray_size(fb);
  if (!stride || off > len || shift > (len-off)/stride ||
      !fits_rows(len,off+shift*stride,stride,w,h)) return fb;
  fb = lean_sarray_ensure_exclusive(fb);
  uint8_t *p = lean_sarray_cptr(fb) + off;
  for (size_t y=0; y<h; ++y) memmove(p+y*stride,p+(y+shift)*stride,w);
  return fb;
}

uint8_t lean_ui_same_rows(b_lean_obj_arg a, b_lean_obj_arg b, size_t off,
                          size_t stride, size_t bytes, size_t rows) {
  size_t len = lean_sarray_size(a) < lean_sarray_size(b) ? lean_sarray_size(a) : lean_sarray_size(b);
  if (off > len || bytes > len - off) return 0;
  if (rows == 0 || bytes == 0) return 1;
  if (!stride || rows - 1 > (len - off - bytes) / stride) return 0;
  for (size_t i = 0; i < rows; ++i)
    if (memcmp(lean_sarray_cptr(a) + off + i * stride,
               lean_sarray_cptr(b) + off + i * stride, bytes)) return 0;
  return 1;
}

typedef uint64_t (*fn6_t)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);

static double icon_coord(const uint8_t *p) { return (int)p[0]+256*(int)p[1]-128; }
static int seg_near(const uint8_t *q, double xlo, double xhi, double lo, double hi, double c) {
  double ax=icon_coord(q), ay=icon_coord(q+2), bx=icon_coord(q+4), by=icon_coord(q+6);
  return (ax<bx?ax:bx)-c<=xhi && (ax>bx?ax:bx)+c>=xlo && (ay<by?ay:by)-c<=hi && (ay>by?ay:by)+c>=lo;
}
/* Match rasterizeIconReference: 16 pixel-center samples, arbitrary stroke_tenths, bounded w*h. */
lean_obj_res lean_ui_icon_mask(b_lean_obj_arg segments, size_t w, size_t h, uint32_t st) {
#ifdef __clang__
#pragma STDC FP_CONTRACT OFF
#endif
  if (!w || !h || w > 1024 || h > w || st > 10000) return lean_alloc_sarray(1,0,0);
  lean_obj_res out = lean_alloc_sarray(1,w*h,w*h);
  uint8_t *dst = lean_sarray_cptr(out); memset(dst, 0, w*h);
  const uint8_t *p = lean_sarray_cptr(segments); size_t n = lean_sarray_size(segments)/8;
  double rad = (double)st / 10.0, r2 = rad*rad, c = rad + 0.5, dw = (double)w;
  for (size_t y=0; y<h; ++y) {
    double lo = (double)y*160.0/dw, hi = (double)(y+1)*160.0/dw;
    int any = 0; for (size_t j=0; j<n && !any; ++j) any = seg_near(p+8*j, -1e9, 1e9, lo, hi, c);
    if (!any) continue;
    for (size_t x=0; x<w; ++x) {
      double xlo = (double)x*160.0/dw, xhi = (double)(x+1)*160.0/dw;
      unsigned cov = 0; for (size_t j=0; j<n && !cov; ++j) cov = seg_near(p+8*j, xlo, xhi, lo, hi, c);
      if (!cov) continue; else cov = 0;
      for (unsigned sy=0; sy<4; ++sy) for (unsigned sx=0; sx<4; ++sx) {
        double px=(x+(sx+0.5)/4)*160/dw, py=(y+(sy+0.5)/4)*160/dw;
        for (size_t j=0; j<n; ++j) {
          const uint8_t *q=p+8*j; double ax=icon_coord(q), ay=icon_coord(q+2);
          double dx=icon_coord(q+4)-ax, dy=icon_coord(q+6)-ay, vx=px-ax, vy=py-ay, len=dx*dx+dy*dy;
          double t=len ? (vx*dx+vy*dy)/len : 0; t=t<0 ? 0 : t>1 ? 1 : t;
          double ex=vx-t*dx, ey=vy-t*dy; if (ex*ex+ey*ey<=r2) { ++cov; break; }
        }
      }
      dst[y*w+x]=(cov*255+8)/16;
    }
  }
  return out;
}

/* Separable RGBA8 box pass; the Lean caller checks dimensions and limits
 * radius to 65535 so the exact integer channel sum fits in uint32_t. */
lean_obj_res lean_ui_box_axis(b_lean_obj_arg src, size_t w, size_t h,
                              size_t r, uint8_t horizontal) {
  size_t size = lean_sarray_size(src);
  if (!w || !h || !r || r > 65535 || w > SIZE_MAX / 4 / h || w*h*4 != size) {
    lean_inc(src); return src;
  }
  lean_obj_res out = lean_alloc_sarray(1, size, size);
  uint8_t *dst = lean_sarray_cptr(out);
  const uint8_t *pixels = lean_sarray_cptr(src);
  size_t lines = horizontal ? h : w, len = horizontal ? w : h;
  size_t stride = horizontal ? 4 : w*4;
  uint32_t width = 2*r+1;
  for (size_t line=0; line<lines; ++line) {
    size_t base = line * (horizontal ? w*4 : 4);
    uint32_t sum[4] = {0};
    for (size_t k=0; k<width; ++k) {
      size_t i = k <= r ? 0 : k-r < len ? k-r : len-1;
      for (size_t c=0; c<4; ++c) sum[c] += pixels[base+i*stride+c];
    }
    for (size_t i=0; i<len; ++i) {
      size_t old = i<r ? 0 : i-r, next = i+r+1<len ? i+r+1 : len-1;
      for (size_t c=0; c<4; ++c) {
        dst[base+i*stride+c] = (sum[c]+r)/width;
        sum[c] = sum[c]-pixels[base+old*stride+c]+pixels[base+next*stride+c];
      }
    }
  }
  return out;
}

lean_obj_res lean_ui_dl_sym(b_lean_obj_arg lib, b_lean_obj_arg sym, lean_obj_arg w) {
  (void)w;
  const char *lib_str = lean_string_cstr(lib), *sym_str = lean_string_cstr(sym);
  void *h = dlopen(lib_str[0] ? lib_str : NULL, RTLD_LAZY | RTLD_LOCAL);
  if (!h) return lean_io_result_mk_ok(lean_box_usize(0));
  return lean_io_result_mk_ok(lean_box_usize((size_t)dlsym(h, sym_str)));
}

lean_obj_res lean_ui_call(size_t fn, b_lean_obj_arg args, lean_obj_arg w) {
  (void)w;
  if (!fn) return io_err("lean_ui_call: null function pointer");
  if (lean_sarray_size(args) < 48) return io_err("lean_ui_call: args requires 48 bytes (6 * u64)");
  uint64_t a[6]; memcpy(a, lean_sarray_cptr(args), 48);
  fn6_t f; memcpy(&f, &fn, sizeof(fn));
  return lean_io_result_mk_ok(lean_box_uint64(f(a[0], a[1], a[2], a[3], a[4], a[5])));
}

lean_obj_res lean_ui_mem_alloc(size_t size, lean_obj_arg w) {
  (void)w; void *p = calloc(1, size ? size : 1);
  return p ? lean_io_result_mk_ok(lean_box_usize((size_t)p)) : io_err("lean_ui_mem_alloc: out of memory");
}

lean_obj_res lean_ui_mem_free(size_t ptr, lean_obj_arg w) {
  (void)w; if (ptr) free((void *)ptr);
  return lean_io_result_mk_ok(lean_box(0));
}

/* Convert directly into the compositor's back buffer, without cloning the frame. */
lean_obj_res lean_ui_present_argb(size_t ptr, b_lean_obj_arg bytes, lean_obj_arg w) {
  (void)w;
  if (!ptr) return io_err("null presentation buffer");
  const uint8_t *restrict src = lean_sarray_cptr(bytes);
  uint8_t *restrict dst = (uint8_t *)ptr;
  size_t n = lean_sarray_size(bytes);
  if (n % 4) return io_err("invalid RGBA frame size");
  for (size_t i = 0; i < n; i += 4) {
    /* Raster source-over already produced premultiplied RGBA. */
    dst[i]   = src[i+2];
    dst[i+1] = src[i+1];
    dst[i+2] = src[i];
    dst[i+3] = src[i+3];
  }
  return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_mem_write(size_t ptr, b_lean_obj_arg bytes, lean_obj_arg w) {
  (void)w;
  size_t sz = lean_sarray_size(bytes);
  if (sz > 0) {
    if (!ptr)
      return io_err("lean_ui_mem_write: null destination pointer");
    memcpy((void *)ptr, lean_sarray_cptr(bytes), sz);
  }
  return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_mem_read(size_t ptr, size_t size, lean_obj_arg w) {
  (void)w;
  if (size > 0 && !ptr)
    return io_err("lean_ui_mem_read: null source pointer");
  lean_obj_res arr = lean_alloc_sarray(1, size, size);
  if (size > 0)
    memcpy(lean_sarray_cptr(arr), (const void *)ptr, size);
  return lean_io_result_mk_ok(arr);
}

/* Fast fixed-point bilinear scaled RGBA8 image blit with SDF rounded corners,
 * optional source sub-rect (for aspect-preserving center-crop), premultiplied alpha
 * blending mode, and multi-threaded horizontal strip parallelism for Retina zoom frames.
 *
 * params:
 *   52 bytes (13 * int32_t LE): [fbW, fbH, dstX, dstY, dstW, dstH,
 *                                clipX0, clipY0, clipX1, clipY1, imgW, imgH, rad]
 *   72 bytes (18 * int32_t LE): + [srcX, srcY, srcW, srcH, flags]
 *                                 flags bit 0: 1 = premultiplied alpha-blend over dst. */
typedef struct {
  uint8_t *dst;
  const uint8_t *src;
  int32_t fbW, dstX, dstY, dstW, dstH;
  int32_t x0, x1, y0, y1;
  int32_t imgW, imgH, rad;
  int32_t srcX, srcY, srcW, srcH;
  int32_t hasAlpha;
  uint64_t stepX_fp, stepY_fp;
} BlitJob;

static void blit_strip(const BlitJob *j, int32_t rowStart, int32_t rowEnd) {
  const int32_t fbW = j->fbW;
  const int32_t dstX = j->dstX, dstY = j->dstY, dstW = j->dstW, dstH = j->dstH;
  const int32_t x0 = j->x0, x1 = j->x1;
  const int32_t imgW = j->imgW, rad = j->rad;
  const int32_t maxSx = j->srcX + j->srcW - 1;
  const int32_t maxSy = j->srcY + j->srcH - 1;
  const int32_t hasAlpha = j->hasAlpha;
  const uint64_t stepX_fp = j->stepX_fp;
  const uint64_t stepY_fp = j->stepY_fp;
  const uint64_t fxStart_fp = ((uint64_t)(uint32_t)j->srcX << 16) +
                              (uint64_t)(uint32_t)(x0 - dstX) * stepX_fp;
  const float rf = (float)rad;
  const uint8_t *restrict src = j->src;
  uint8_t *restrict dst = j->dst;

  for (int32_t py = rowStart; py < rowEnd; ++py) {
    const int32_t dy = py - dstY;
    const uint64_t fy_fp = ((uint64_t)(uint32_t)j->srcY << 16) + (uint64_t)(uint32_t)dy * stepY_fp;
    int32_t sy0 = (int32_t)(fy_fp >> 16);
    if (sy0 > maxSy) sy0 = maxSy;
    const int32_t sy1 = sy0 < maxSy ? sy0 + 1 : maxSy;
    const uint32_t wy = (uint32_t)((fy_fp >> 8) & 0xFFu);
    const uint32_t iwy = 256u - wy;
    const uint8_t *restrict rowS0 = src + (size_t)sy0 * (size_t)imgW * 4;
    const uint8_t *restrict rowS1 = src + (size_t)sy1 * (size_t)imgW * 4;
    uint8_t *restrict rowOut = dst + ((size_t)py * (size_t)fbW + (size_t)x0) * 4;
    const int inCornerY = rad > 0 && (dy < rad || dy >= dstH - rad);

    if (!inCornerY && !hasAlpha) {
      /* Hot path: straight interior scanlines of opaque photos (99%+ of zoom pixels). */
      uint64_t fx_fp = fxStart_fp;
      for (int32_t px = x0; px < x1; ++px, rowOut += 4, fx_fp += stepX_fp) {
        int32_t sx0 = (int32_t)(fx_fp >> 16);
        if (sx0 > maxSx) sx0 = maxSx;
        const int32_t sx1 = sx0 < maxSx ? sx0 + 1 : maxSx;
        const uint32_t wx = (uint32_t)((fx_fp >> 8) & 0xFFu);
        const uint32_t iwx = 256u - wx;
        const uint8_t *p00 = rowS0 + (size_t)sx0 * 4;
        const uint8_t *p10 = rowS0 + (size_t)sx1 * 4;
        const uint8_t *p01 = rowS1 + (size_t)sx0 * 4;
        const uint8_t *p11 = rowS1 + (size_t)sx1 * 4;
        const uint32_t w00 = iwx * iwy, w10 = wx * iwy, w01 = iwx * wy, w11 = wx * wy;
        rowOut[0] = (uint8_t)((p00[0] * w00 + p10[0] * w10 + p01[0] * w01 + p11[0] * w11 + 32768u) >> 16);
        rowOut[1] = (uint8_t)((p00[1] * w00 + p10[1] * w10 + p01[1] * w01 + p11[1] * w11 + 32768u) >> 16);
        rowOut[2] = (uint8_t)((p00[2] * w00 + p10[2] * w10 + p01[2] * w01 + p11[2] * w11 + 32768u) >> 16);
        rowOut[3] = 255;
      }
      continue;
    }

    const float cdy = dy < rad ? (rf - ((float)dy + 0.5f)) : (((float)dy + 0.5f) - (float)(dstH - rad));
    uint64_t fx_fp = fxStart_fp;
    for (int32_t px = x0; px < x1; ++px, rowOut += 4, fx_fp += stepX_fp) {
      const int32_t dx = px - dstX;
      uint32_t cov = 255;
      if (inCornerY && (dx < rad || dx >= dstW - rad)) {
        const float cdx = dx < rad ? (rf - ((float)dx + 0.5f)) : (((float)dx + 0.5f) - (float)(dstW - rad));
        const float dist = sqrtf(cdx * cdx + cdy * cdy) - rf;
        if (dist >= 0.5f) continue;
        if (dist > -0.5f) cov = (uint32_t)((0.5f - dist) * 255.0f + 0.5f);
      }
      int32_t sx0 = (int32_t)(fx_fp >> 16);
      if (sx0 > maxSx) sx0 = maxSx;
      const int32_t sx1 = sx0 < maxSx ? sx0 + 1 : maxSx;
      const uint32_t wx = (uint32_t)((fx_fp >> 8) & 0xFFu);
      const uint32_t iwx = 256u - wx;
      const uint8_t *p00 = rowS0 + (size_t)sx0 * 4;
      const uint8_t *p10 = rowS0 + (size_t)sx1 * 4;
      const uint8_t *p01 = rowS1 + (size_t)sx0 * 4;
      const uint8_t *p11 = rowS1 + (size_t)sx1 * 4;
      const uint32_t w00 = iwx * iwy, w10 = wx * iwy, w01 = iwx * wy, w11 = wx * wy;
      uint32_t r = (p00[0] * w00 + p10[0] * w10 + p01[0] * w01 + p11[0] * w11 + 32768u) >> 16;
      uint32_t g = (p00[1] * w00 + p10[1] * w10 + p01[1] * w01 + p11[1] * w11 + 32768u) >> 16;
      uint32_t b = (p00[2] * w00 + p10[2] * w10 + p01[2] * w01 + p11[2] * w11 + 32768u) >> 16;
      if (hasAlpha) {
        uint32_t a = (p00[3] * w00 + p10[3] * w10 + p01[3] * w01 + p11[3] * w11 + 32768u) >> 16;
        if (cov < 255u) {
          r = (r * cov + 127u) / 255u;
          g = (g * cov + 127u) / 255u;
          b = (b * cov + 127u) / 255u;
          a = (a * cov + 127u) / 255u;
        }
        if (a == 0u) continue;
        if (a >= 255u) {
          rowOut[0] = (uint8_t)r; rowOut[1] = (uint8_t)g; rowOut[2] = (uint8_t)b; rowOut[3] = 255;
        } else {
          const uint32_t inv = 255u - a;
          const uint32_t or_ = r + (rowOut[0] * inv + 127u) / 255u;
          const uint32_t og_ = g + (rowOut[1] * inv + 127u) / 255u;
          const uint32_t ob_ = b + (rowOut[2] * inv + 127u) / 255u;
          const uint32_t oa_ = a + (rowOut[3] * inv + 127u) / 255u;
          rowOut[0] = (uint8_t)(or_ > 255u ? 255u : or_);
          rowOut[1] = (uint8_t)(og_ > 255u ? 255u : og_);
          rowOut[2] = (uint8_t)(ob_ > 255u ? 255u : ob_);
          rowOut[3] = (uint8_t)(oa_ > 255u ? 255u : oa_);
        }
      } else if (cov >= 255u) {
        rowOut[0] = (uint8_t)r; rowOut[1] = (uint8_t)g; rowOut[2] = (uint8_t)b; rowOut[3] = 255;
      } else {
        const uint32_t inv = 255u - cov;
        rowOut[0] = (uint8_t)((r * cov + rowOut[0] * inv + 127u) / 255u);
        rowOut[1] = (uint8_t)((g * cov + rowOut[1] * inv + 127u) / 255u);
        rowOut[2] = (uint8_t)((b * cov + rowOut[2] * inv + 127u) / 255u);
        rowOut[3] = (uint8_t)(cov + (rowOut[3] * inv + 127u) / 255u);
      }
    }
  }
}

#define BLIT_MAX_WORKERS 7

typedef struct {
  pthread_mutex_t mu;
  pthread_cond_t cv_work;
  pthread_cond_t cv_done;
  pthread_t threads[BLIT_MAX_WORKERS];
  int num_workers;
  int initialized;
  uint64_t generation;
  int pending;
  const BlitJob *job;
  int32_t strip_y0[BLIT_MAX_WORKERS];
  int32_t strip_y1[BLIT_MAX_WORKERS];
} BlitPool;

static BlitPool g_blit_pool = {
  .mu = PTHREAD_MUTEX_INITIALIZER,
  .cv_work = PTHREAD_COND_INITIALIZER,
  .cv_done = PTHREAD_COND_INITIALIZER,
  .num_workers = 0,
  .initialized = 0,
  .generation = 0,
  .pending = 0,
  .job = NULL,
};

static void *blit_worker_main(void *arg) {
  int idx = (int)(intptr_t)arg;
  uint64_t last_gen = 0;
  for (;;) {
    pthread_mutex_lock(&g_blit_pool.mu);
    while (g_blit_pool.generation == last_gen) {
      pthread_cond_wait(&g_blit_pool.cv_work, &g_blit_pool.mu);
    }
    last_gen = g_blit_pool.generation;
    const BlitJob *job = g_blit_pool.job;
    int32_t r0 = g_blit_pool.strip_y0[idx];
    int32_t r1 = g_blit_pool.strip_y1[idx];
    pthread_mutex_unlock(&g_blit_pool.mu);

    if (job && r1 > r0) {
      blit_strip(job, r0, r1);
    }

    pthread_mutex_lock(&g_blit_pool.mu);
    g_blit_pool.pending -= 1;
    if (g_blit_pool.pending == 0) {
      pthread_cond_signal(&g_blit_pool.cv_done);
    }
    pthread_mutex_unlock(&g_blit_pool.mu);
  }
  return NULL;
}

static void blit_pool_init_locked(void) {
  if (g_blit_pool.initialized) return;
  g_blit_pool.initialized = 1;
  long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
  int want = (ncpu > 1) ? (int)(ncpu - 1) : 0;
  if (want > BLIT_MAX_WORKERS) want = BLIT_MAX_WORKERS;
  int created = 0;
  for (int i = 0; i < want; ++i) {
    if (pthread_create(&g_blit_pool.threads[created], NULL, blit_worker_main, (void *)(intptr_t)created) == 0) {
      pthread_detach(g_blit_pool.threads[created]);
      created++;
    }
  }
  g_blit_pool.num_workers = created;
}

lean_obj_res lean_ui_blit_image(lean_obj_arg fb, b_lean_obj_arg img, b_lean_obj_arg params) {
  size_t plen = lean_sarray_size(params);
  if (plen < 52) return fb;
  int32_t p[18];
  memset(p, 0, sizeof(p));
  memcpy(p, lean_sarray_cptr(params), plen >= 72 ? 72 : 52);
  int32_t fbW = p[0], fbH = p[1], dstX = p[2], dstY = p[3], dstW = p[4], dstH = p[5];
  int32_t cx0 = p[6], cy0 = p[7], cx1 = p[8], cy1 = p[9];
  int32_t imgW = p[10], imgH = p[11], rad = p[12];
  if (fbW <= 0 || fbH <= 0 || dstW <= 0 || dstH <= 0 || imgW <= 0 || imgH <= 0) return fb;
  if ((size_t)fbW * (size_t)fbH * 4 > lean_sarray_size(fb)) return fb;
  if ((size_t)imgW * (size_t)imgH * 4 > lean_sarray_size(img)) return fb;
  int32_t srcX = 0, srcY = 0, srcW = imgW, srcH = imgH, flags = 0;
  if (plen >= 72) {
    if (p[15] > 0 && p[16] > 0) {
      srcX = p[13] < 0 ? 0 : (p[13] >= imgW ? imgW - 1 : p[13]);
      srcY = p[14] < 0 ? 0 : (p[14] >= imgH ? imgH - 1 : p[14]);
      srcW = p[15];
      srcH = p[16];
      if (srcX + srcW > imgW) srcW = imgW - srcX;
      if (srcY + srcH > imgH) srcH = imgH - srcY;
      if (srcW <= 0) srcW = 1;
      if (srcH <= 0) srcH = 1;
    }
    flags = p[17];
  }
  int32_t x0 = dstX > cx0 ? dstX : cx0; if (x0 < 0) x0 = 0;
  int32_t y0 = dstY > cy0 ? dstY : cy0; if (y0 < 0) y0 = 0;
  int32_t x1 = dstX + dstW < cx1 ? dstX + dstW : cx1; if (x1 > fbW) x1 = fbW;
  int32_t y1 = dstY + dstH < cy1 ? dstY + dstH : cy1; if (y1 > fbH) y1 = fbH;
  if (x1 <= x0 || y1 <= y0) return fb;
  int32_t maxR = (dstW < dstH ? dstW : dstH) / 2;
  if (rad < 0) rad = 0;
  if (rad > maxR) rad = maxR;

  fb = lean_sarray_ensure_exclusive(fb);
  double scaleX = (srcW > 1 && dstW > 1) ? (double)(srcW - 1) / (double)(dstW - 1) : 0.0;
  double scaleY = (srcH > 1 && dstH > 1) ? (double)(srcH - 1) / (double)(dstH - 1) : 0.0;

  BlitJob job;
  job.dst = lean_sarray_cptr(fb);
  job.src = lean_sarray_cptr(img);
  job.fbW = fbW;
  job.dstX = dstX; job.dstY = dstY; job.dstW = dstW; job.dstH = dstH;
  job.x0 = x0; job.x1 = x1; job.y0 = y0; job.y1 = y1;
  job.imgW = imgW; job.imgH = imgH; job.rad = rad;
  job.srcX = srcX; job.srcY = srcY; job.srcW = srcW; job.srcH = srcH;
  job.hasAlpha = (flags & 1) ? 1 : 0;
  job.stepX_fp = (uint64_t)(scaleX * 65536.0 + 0.5);
  job.stepY_fp = (uint64_t)(scaleY * 65536.0 + 0.5);

  int32_t rows = y1 - y0;
  size_t area = (size_t)(x1 - x0) * (size_t)rows;
  if (area < 65536u || rows < 32) {
    blit_strip(&job, y0, y1);
    return fb;
  }

  pthread_mutex_lock(&g_blit_pool.mu);
  blit_pool_init_locked();
  int nw = g_blit_pool.num_workers;
  if (nw <= 0) {
    pthread_mutex_unlock(&g_blit_pool.mu);
    blit_strip(&job, y0, y1);
    return fb;
  }
  int total_strips = nw + 1;
  int32_t main_r0 = y0;
  int32_t main_r1 = y0 + rows / total_strips;
  g_blit_pool.job = &job;
  g_blit_pool.pending = nw;
  for (int i = 0; i < nw; ++i) {
    int32_t s0 = y0 + (int32_t)(((int64_t)rows * (i + 1)) / total_strips);
    int32_t s1 = (i + 1 == nw) ? y1 : (y0 + (int32_t)(((int64_t)rows * (i + 2)) / total_strips));
    g_blit_pool.strip_y0[i] = s0;
    g_blit_pool.strip_y1[i] = s1;
  }
  g_blit_pool.generation += 1;
  pthread_cond_broadcast(&g_blit_pool.cv_work);
  pthread_mutex_unlock(&g_blit_pool.mu);

  if (main_r1 > main_r0) {
    blit_strip(&job, main_r0, main_r1);
  }

  pthread_mutex_lock(&g_blit_pool.mu);
  while (g_blit_pool.pending > 0) {
    pthread_cond_wait(&g_blit_pool.cv_done, &g_blit_pool.mu);
  }
  g_blit_pool.job = NULL;
  pthread_mutex_unlock(&g_blit_pool.mu);
  return fb;
}
