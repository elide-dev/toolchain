// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
/* Links one symbol from each covered component. HAVE_* macros come from
   component_link in scripts/lib/components.sh. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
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
#include <openssl/crypto.h>
#include <string.h>
#endif
#ifdef HAVE_MIMALLOC
#include <mimalloc.h>
#endif
#ifdef HAVE_SQLITE3ELIDE
#include <sqlite3.h>
/* From sqlite3jni.h, which needs jni.h: the shim must be inside libsqlite3elide.a. */
extern int sqlite_isStatic(void *env, void *reserved);
#endif

int main(void) {
#ifdef HAVE_ZLIB
  printf("zlib %s\n", zlibVersion());
#endif
#ifdef HAVE_ZSTD
  printf("zstd %u\n", ZSTD_versionNumber());
#endif
#ifdef HAVE_LIBJPEG
  {
    unsigned char rgb[8 * 8 * 3];
    unsigned char *jpg = NULL;
    unsigned long jpg_size = 0;
    struct jpeg_compress_struct cinfo;
    struct jpeg_decompress_struct dinfo;
    struct jpeg_error_mgr cjerr, djerr;
    for (size_t i = 0; i < sizeof(rgb); i++) rgb[i] = (unsigned char)((i * 37) & 0xff);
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
    if (!jpg || jpg_size == 0) { fprintf(stderr, "libjpeg: empty encode\n"); return 1; }
    dinfo.err = jpeg_std_error(&djerr);
    jpeg_create_decompress(&dinfo);
    jpeg_mem_src(&dinfo, jpg, jpg_size);
    jpeg_read_header(&dinfo, TRUE);
    jpeg_start_decompress(&dinfo);
    unsigned char decoded[8 * 8 * 3];
    while (dinfo.output_scanline < dinfo.output_height) {
      JSAMPROW row = &decoded[dinfo.output_scanline * 8 * 3];
      jpeg_read_scanlines(&dinfo, &row, 1);
    }
    int ok = dinfo.output_width == 8 && dinfo.output_height == 8;
    jpeg_finish_decompress(&dinfo);
    jpeg_destroy_decompress(&dinfo);
    free(jpg);
    if (!ok) { fprintf(stderr, "libjpeg: bad decode dimensions\n"); return 1; }
    printf("libjpeg %d (%lu bytes)\n", JPEG_LIB_VERSION, jpg_size);
  }
#endif
#ifdef HAVE_BROTLI
  printf("brotli %u\n", BrotliDecoderVersion());
#endif
#ifdef HAVE_SNAPPY
  printf("snappy %zu\n", snappy_max_compressed_length(16));
#endif
#ifdef HAVE_LZ4
  printf("lz4 %d\n", LZ4_versionNumber());
#endif
#ifdef HAVE_CRC32C
  printf("crc32c %u\n", crc32c_value((const uint8_t *)"abc", 3));
#endif
#ifdef HAVE_CRYPTO
  const char *crypto_version = OpenSSL_version(OPENSSL_VERSION);
  printf("crypto %s\n", crypto_version);
#ifdef OPENSSL_IS_AWSLC
  if (strcmp(crypto_version, "AWS-LC " AWSLC_VERSION_NUMBER_STRING) != 0) {
    fprintf(stderr, "AWS-LC header/library mismatch: expected %s, got %s\n",
            AWSLC_VERSION_NUMBER_STRING, crypto_version);
    return 1;
  }
#endif
#endif
#ifdef HAVE_MIMALLOC
  void *p = mi_malloc(16);
  mi_free(p);
  printf("mimalloc ok\n");
#endif
#ifdef HAVE_SQLITE3ELIDE
  {
    sqlite3 *db = NULL;
    if (sqlite3_libversion_number() != SQLITE_VERSION_NUMBER) { fprintf(stderr, "sqlite3elide: header/library mismatch\n"); return 1; }
    if (!sqlite3_compileoption_used("MAX_ATTACHED=25") || !sqlite3_compileoption_used("ENABLE_API_ARMOR")) {
      fprintf(stderr, "sqlite3elide: compile options missing\n"); return 1;
    }
    if (!sqlite_isStatic(NULL, NULL)) { fprintf(stderr, "sqlite3elide: shim not built with SQLITE_GVM_STATIC\n"); return 1; }
    if (sqlite3_open(":memory:", &db) != SQLITE_OK ||
        sqlite3_exec(db, "CREATE VIRTUAL TABLE t USING fts5(x); INSERT INTO t VALUES('ok');", NULL, NULL, NULL) != SQLITE_OK) {
      fprintf(stderr, "sqlite3elide: %s\n", db ? sqlite3_errmsg(db) : "open failed"); return 1;
    }
    /* Exercise both the transient sentinel and a real destructor under LTO. */
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, "SELECT upper(?1 || ?2)", -1, &stmt, NULL) != SQLITE_OK ||
        sqlite3_bind_text(stmt, 1, "o", -1, SQLITE_TRANSIENT) != SQLITE_OK ||
        sqlite3_bind_text(stmt, 2, sqlite3_mprintf("k"), -1, sqlite3_free) != SQLITE_OK ||
        sqlite3_step(stmt) != SQLITE_ROW || sqlite3_column_bytes(stmt, 0) != 2 ||
        sqlite3_column_text(stmt, 0)[0] != 'O' || sqlite3_column_text(stmt, 0)[1] != 'K') {
      fprintf(stderr, "sqlite3elide: text binding failed\n");
      return 1;
    }
    if (sqlite3_finalize(stmt) != SQLITE_OK || sqlite3_close(db) != SQLITE_OK) return 1;
    printf("sqlite3elide %s\n", sqlite3_libversion());
  }
#endif
#ifdef HAVE_OPENBLAS
  {
    double a[4] = {1.0, 2.0, 3.0, 4.0};
    double b[4] = {5.0, 6.0, 7.0, 8.0};
    double c[4] = {0.0, 0.0, 0.0, 0.0};
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 2, 2, 2, 1.0, a, 2, b, 2, 0.0, c, 2);
    if (c[0] != 19.0 || c[1] != 22.0 || c[2] != 43.0 || c[3] != 50.0) {
      fprintf(stderr, "openblas: bad dgemm result\n");
      return 1;
    }
    printf("openblas %s\n", openblas_get_config());
  }
#endif
  return 0;
}
