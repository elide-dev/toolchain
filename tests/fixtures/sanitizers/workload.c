// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
/* Sanitizer add-on false-positive check: push real data through every enabled component and
   branch on everything they write. Buffers are heap-allocated on purpose: MSan treats static
   storage as initialised, which would hide stores made by uninstrumented code (spike D).
   HAVE_* macros come from component_link in scripts/lib/components.sh (HAVE_BROTLI also links
   -lbrotlienc here). Exit 0 iff every round trip matches. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef HAVE_ZLIB
#include <zlib.h>
#endif
#ifdef HAVE_ZSTD
#include <zstd.h>
#endif
#ifdef HAVE_LIBJPEG
#include <jpeglib.h>
#endif
#ifdef HAVE_OPENBLAS
#include <openblas/cblas.h>
#endif
#ifdef HAVE_BROTLI
#include <brotli/decode.h>
#include <brotli/encode.h>
#endif
#ifdef HAVE_SNAPPY
#include <snappy-c.h>
#endif
#ifdef HAVE_LZ4
#include <lz4.h>
#endif
#ifdef HAVE_CRC32C
#include <crc32c/crc32c.h>
#endif
#ifdef HAVE_CRYPTO
#include <openssl/sha.h>
#endif
#ifdef HAVE_MIMALLOC
#include <mimalloc.h>
#endif

#define N 65536
static unsigned char *in, *out, *back;

static int check(const char *name, size_t n) {
  int ok = n == N && memcmp(back, in, N) == 0;
  printf("%-7s %s\n", name, ok ? "ok" : "MISMATCH");
  memset(back, 0, N);
  return ok ? 0 : 1;
}

int main(void) {
  int rc = 0;
  in = malloc(N);
  out = malloc(2 * N);
  back = malloc(N);
  if (!in || !out || !back) return 2;
  for (int i = 0; i < N; i++) in[i] = (unsigned char)("elide toolchain "[i % 16] ^ (i / 997));
#ifdef HAVE_ZLIB
  {
    uLongf zl = 2 * N, zb = N;
    if (compress2(out, &zl, in, N, 6) != Z_OK || uncompress(back, &zb, out, zl) != Z_OK) zb = 0;
    rc |= check("zlib", zb);
  }
#endif
#ifdef HAVE_OPENBLAS
  {
    /* Exercise threaded level-1 BLAS (daxpy with n >= 65536 > 10000 threshold hits legacy_exec
       for CFI) and threaded level-3 BLAS (72^3 = 373248 > 262144 threshold hits multithread dgemm
       for TSan) into an uninitialized malloc buffer (beta=0.0) so MSan verifies stores. */
    openblas_set_num_threads(4);
    const int vn = 65536;
    double *vx = malloc((size_t)vn * sizeof(double));
    double *vy = malloc((size_t)vn * sizeof(double));
    const int m = 72;
    double *a = malloc((size_t)(m * m) * sizeof(double));
    double *b = malloc((size_t)(m * m) * sizeof(double));
    double *c = malloc((size_t)(m * m) * sizeof(double));
    if (!vx || !vy || !a || !b || !c) return 2;
    for (int i = 0; i < vn; i++) {
      vx[i] = 1.5;
      vy[i] = 2.0;
    }
    cblas_daxpy(vn, 2.0, vx, 1, vy, 1);
    for (int i = 0; i < m * m; i++) {
      a[i] = 1.0;
      b[i] = 2.0;
    }
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, m, m, m, 1.0, a, m, b, m, 0.0, c, m);
    int ok = vy[0] == 5.0 && vy[vn - 1] == 5.0
        && c[0] == (double)(2 * m) && c[m * m - 1] == (double)(2 * m);
    printf("openblas %s\n", ok ? "ok" : "MISMATCH");
    if (!ok) rc |= 1;
    free(vx);
    free(vy);
    free(a);
    free(b);
    free(c);
  }
#endif
#ifdef HAVE_ZSTD
  {
    size_t s = ZSTD_compress(out, 2 * N, in, N, 3);
    size_t d = ZSTD_isError(s) ? 0 : ZSTD_decompress(back, N, out, s);
    rc |= check("zstd", ZSTD_isError(d) ? 0 : d);
  }
#endif
#ifdef HAVE_LIBJPEG
  {
    unsigned char *rgb = malloc(8 * 8 * 3);
    unsigned char *dec = malloc(8 * 8 * 3);
    unsigned char *jpg = NULL;
    unsigned long jpg_size = 0;
    if (!rgb || !dec) return 2;
    for (int i = 0; i < 8 * 8 * 3; i++) rgb[i] = in[i];
    struct jpeg_compress_struct cinfo;
    struct jpeg_decompress_struct dinfo;
    struct jpeg_error_mgr cjerr, djerr;
    cinfo.err = jpeg_std_error(&cjerr);
    jpeg_create_compress(&cinfo);
    jpeg_mem_dest(&cinfo, &jpg, &jpg_size);
    cinfo.image_width = 8;
    cinfo.image_height = 8;
    cinfo.input_components = 3;
    cinfo.in_color_space = JCS_RGB;
    jpeg_set_defaults(&cinfo);
    jpeg_start_compress(&cinfo, TRUE);
    while (cinfo.next_scanline < cinfo.image_height) {
      JSAMPROW row = &rgb[cinfo.next_scanline * 8 * 3];
      jpeg_write_scanlines(&cinfo, &row, 1);
    }
    jpeg_finish_compress(&cinfo);
    jpeg_destroy_compress(&cinfo);
    int ok = jpg != NULL && jpg_size > 0;
    if (ok) {
      dinfo.err = jpeg_std_error(&djerr);
      jpeg_create_decompress(&dinfo);
      jpeg_mem_src(&dinfo, jpg, jpg_size);
      jpeg_read_header(&dinfo, TRUE);
      jpeg_start_decompress(&dinfo);
      while (dinfo.output_scanline < dinfo.output_height) {
        JSAMPROW row = &dec[dinfo.output_scanline * 8 * 3];
        jpeg_read_scanlines(&dinfo, &row, 1);
      }
      unsigned int sum = 0;
      for (int i = 0; i < 8 * 8 * 3; i++) sum += dec[i];
      ok = dinfo.output_width == 8 && dinfo.output_height == 8 && sum > 0;
      jpeg_finish_decompress(&dinfo);
      jpeg_destroy_decompress(&dinfo);
    }
    printf("libjpeg %s\n", ok ? "ok" : "MISMATCH");
    if (!ok) rc |= 1;
    free(jpg);
    free(dec);
    free(rgb);
  }
#endif
#ifdef HAVE_LZ4
  {
    int l = LZ4_compress_default((const char *)in, (char *)out, N, 2 * N);
    int d = l > 0 ? LZ4_decompress_safe((const char *)out, (char *)back, l, N) : -1;
    rc |= check("lz4", d < 0 ? 0 : (size_t)d);
  }
#endif
#ifdef HAVE_BROTLI
  {
    size_t bl = 2 * N, bd = N;
    if (!BrotliEncoderCompress(5, 22, BROTLI_MODE_GENERIC, N, in, &bl, out)
        || BrotliDecoderDecompress(bl, out, &bd, back) != BROTLI_DECODER_RESULT_SUCCESS) bd = 0;
    rc |= check("brotli", bd);
  }
#endif
#ifdef HAVE_SNAPPY
  {
    size_t sl = 2 * N, sd = N;
    if (snappy_compress((const char *)in, N, (char *)out, &sl) != SNAPPY_OK
        || snappy_uncompress((const char *)out, sl, (char *)back, &sd) != SNAPPY_OK) sd = 0;
    rc |= check("snappy", sd);
  }
#endif
#ifdef HAVE_CRYPTO
  {
    unsigned char *h = malloc(SHA256_DIGEST_LENGTH);
    SHA256(in, N, h);
    printf("sha256  %s\n", h[0] & 1 ? "odd" : "even");
    free(h);
  }
#endif
#ifdef HAVE_CRC32C
  printf("crc32c  %s\n", crc32c_value(in, N) & 1 ? "odd" : "even");
#endif
#ifdef HAVE_MIMALLOC
  {
    char *m = mi_malloc(N);
    memcpy(m, in, N);
    rc |= memcmp(m, in, N) != 0;
    mi_free(m);
  }
#endif
  free(in);
  free(out);
  free(back);
  return rc;
}
