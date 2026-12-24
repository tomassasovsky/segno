/*
 * engine_digest.c — SHA-256, file-range digests, directory, file and volume
 * sync (#1198, #1801, #1797) and a rename that never replaces (#1177).
 *
 * THREAD OWNERSHIP: none. Nothing here touches an engine: every function is
 * a question about bytes or about a path, so the Dart side may call the
 * public ones from a background isolate without an engine handle, and the
 * performance drain may hash on its own thread.
 *
 * Why these live in the engine: recorded audio is identified by the SHA-256
 * of its samples (plan docs/plan/2026-10-06-feat-recording-recovery-plan.md,
 * D6), the drain must hash the parts it writes without reading them back, and
 * Dart has no way to fsync a directory, which the atomic publication of a
 * bundle needs after its rename (D5). One implementation serves all three.
 *
 * The SHA-256 compression function is written directly from FIPS 180-4
 * (sections 4.1.2, 4.2.2, 5.3.3 and 6.2) and is checked against the
 * standard's own test vectors in test_engine_core.c.
 */
/* Large-file offsets on a 32-bit build: fseeko/fstat take off_t. Before any
 * system header. */
#if !defined(_WIN32) && !defined(_FILE_OFFSET_BITS)
#define _FILE_OFFSET_BITS 64
#endif

#include "engine_digest.h"

#include <errno.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#include "engine_internal.h" /* le_fs_trace_syncs_for_test */
#include "segno_engine_api.h"

#if defined(_WIN32)
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__linux__)
#include <sys/syscall.h>
#ifndef RENAME_NOREPLACE
#define RENAME_NOREPLACE (1 << 0)
#endif
#endif
#endif

/* ---- SHA-256 (FIPS 180-4) ---- */

static const uint32_t le_sha256_k[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu,
    0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u, 0xd807aa98u, 0x12835b01u,
    0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u,
    0xc19bf174u, 0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
    0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau, 0x983e5152u,
    0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u,
    0x06ca6351u, 0x14292967u, 0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu,
    0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u,
    0xd6990624u, 0xf40e3585u, 0x106aa070u, 0x19a4c116u, 0x1e376c08u,
    0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu,
    0x682e6ff3u, 0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
    0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u};

static uint32_t le_rotr32(uint32_t x, unsigned n) {
  return (x >> n) | (x << (32u - n));
}

static void le_sha256_compress(uint32_t state[8], const uint8_t block[64]) {
  uint32_t w[64];
  for (int t = 0; t < 16; ++t) {
    w[t] = ((uint32_t)block[4 * t] << 24) | ((uint32_t)block[4 * t + 1] << 16) |
           ((uint32_t)block[4 * t + 2] << 8) | (uint32_t)block[4 * t + 3];
  }
  for (int t = 16; t < 64; ++t) {
    const uint32_t s0 =
        le_rotr32(w[t - 15], 7) ^ le_rotr32(w[t - 15], 18) ^ (w[t - 15] >> 3);
    const uint32_t s1 =
        le_rotr32(w[t - 2], 17) ^ le_rotr32(w[t - 2], 19) ^ (w[t - 2] >> 10);
    w[t] = w[t - 16] + s0 + w[t - 7] + s1;
  }
  uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
  uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
  for (int t = 0; t < 64; ++t) {
    const uint32_t big_s1 = le_rotr32(e, 6) ^ le_rotr32(e, 11) ^ le_rotr32(e, 25);
    const uint32_t ch = (e & f) ^ (~e & g);
    const uint32_t t1 = h + big_s1 + ch + le_sha256_k[t] + w[t];
    const uint32_t big_s0 = le_rotr32(a, 2) ^ le_rotr32(a, 13) ^ le_rotr32(a, 22);
    const uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
    const uint32_t t2 = big_s0 + maj;
    h = g;
    g = f;
    f = e;
    e = d + t1;
    d = c;
    c = b;
    b = a;
    a = t1 + t2;
  }
  state[0] += a;
  state[1] += b;
  state[2] += c;
  state[3] += d;
  state[4] += e;
  state[5] += f;
  state[6] += g;
  state[7] += h;
}

void le_sha256_init(le_sha256_ctx* ctx) {
  static const uint32_t initial[8] = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u,
                                      0xa54ff53au, 0x510e527fu, 0x9b05688cu,
                                      0x1f83d9abu, 0x5be0cd19u};
  memcpy(ctx->state, initial, sizeof(initial));
  ctx->total_bytes = 0;
  ctx->block_len = 0;
}

void le_sha256_update(le_sha256_ctx* ctx, const void* data, size_t len) {
  const uint8_t* p = (const uint8_t*)data;
  ctx->total_bytes += (uint64_t)len;
  if (ctx->block_len > 0) {
    const size_t take = 64 - ctx->block_len < len ? 64 - ctx->block_len : len;
    memcpy(ctx->block + ctx->block_len, p, take);
    ctx->block_len += take;
    p += take;
    len -= take;
    if (ctx->block_len < 64) return;
    le_sha256_compress(ctx->state, ctx->block);
    ctx->block_len = 0;
  }
  while (len >= 64) {
    le_sha256_compress(ctx->state, p);
    p += 64;
    len -= 64;
  }
  if (len > 0) {
    memcpy(ctx->block, p, len);
    ctx->block_len = len;
  }
}

void le_sha256_final(le_sha256_ctx* ctx, uint8_t out[LE_SHA256_BYTES]) {
  const uint64_t bit_len = ctx->total_bytes * 8u;
  /* Padding (5.1.1): one 0x80 byte, zeros to 56 mod 64, the 64-bit length. */
  ctx->block[ctx->block_len++] = 0x80;
  if (ctx->block_len > 56) {
    memset(ctx->block + ctx->block_len, 0, 64 - ctx->block_len);
    le_sha256_compress(ctx->state, ctx->block);
    ctx->block_len = 0;
  }
  memset(ctx->block + ctx->block_len, 0, 56 - ctx->block_len);
  for (int i = 0; i < 8; ++i) {
    ctx->block[56 + i] = (uint8_t)(bit_len >> (56 - 8 * i));
  }
  le_sha256_compress(ctx->state, ctx->block);
  for (int i = 0; i < 8; ++i) {
    out[4 * i] = (uint8_t)(ctx->state[i] >> 24);
    out[4 * i + 1] = (uint8_t)(ctx->state[i] >> 16);
    out[4 * i + 2] = (uint8_t)(ctx->state[i] >> 8);
    out[4 * i + 3] = (uint8_t)ctx->state[i];
  }
}

/* ---- public, engine-free entry points ---- */

_Static_assert(sizeof(le_sha256_ctx) <= LE_DIGEST_STATE_BYTES,
               "LE_DIGEST_STATE_BYTES must hold le_sha256_ctx");

int32_t le_digest_begin(void* state, uint64_t state_bytes) {
  if (state == NULL || state_bytes < LE_DIGEST_STATE_BYTES) {
    return LE_ERR_INVALID;
  }
  le_sha256_init((le_sha256_ctx*)state);
  return LE_OK;
}

int32_t le_digest_update(void* state, const void* data, uint64_t length) {
  if (state == NULL || (data == NULL && length > 0)) return LE_ERR_INVALID;
  if ((uint64_t)(size_t)length != length) return LE_ERR_INVALID;
  if (length > 0) le_sha256_update((le_sha256_ctx*)state, data, (size_t)length);
  return LE_OK;
}

int32_t le_digest_end(void* state, uint8_t* out) {
  if (state == NULL || out == NULL) return LE_ERR_INVALID;
  le_sha256_final((le_sha256_ctx*)state, out);
  return LE_OK;
}

int32_t le_digest_bytes(const void* data, uint64_t length, uint8_t* out) {
  if (out == NULL || (data == NULL && length > 0)) return LE_ERR_INVALID;
  if ((uint64_t)(size_t)length != length) return LE_ERR_INVALID;
  le_sha256_ctx ctx;
  le_sha256_init(&ctx);
  if (length > 0) le_sha256_update(&ctx, data, (size_t)length);
  le_sha256_final(&ctx, out);
  return LE_OK;
}

#if defined(_WIN32)
/* `path` is UTF-8 from Dart; the W entry points read it correctly whatever the
 * active ANSI code page is (the same reasoning as le_volume_space). */
static int le_digest_widen(const char* path, WCHAR* wide, int cap) {
  return MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, cap) > 0;
}
#endif

#define LE_DIGEST_READ_CHUNK 65536

int32_t le_digest_file(const char* path, uint64_t offset, uint64_t length,
                       uint8_t* out) {
  if (path == NULL || path[0] == '\0' || out == NULL) return LE_ERR_INVALID;
  uint64_t size = 0;
  FILE* f = NULL;
#if defined(_WIN32)
  WCHAR wide[1024];
  if (!le_digest_widen(path, wide, (int)(sizeof(wide) / sizeof(wide[0])))) {
    return LE_ERR_INVALID;
  }
  f = _wfopen(wide, L"rb");
  if (f == NULL) return errno == ENOENT ? LE_ERR_NOT_FOUND : LE_ERR_DEVICE;
  if (_fseeki64(f, 0, SEEK_END) != 0) goto fail;
  const __int64 end = _ftelli64(f);
  if (end < 0) goto fail;
  size = (uint64_t)end;
#else
  f = fopen(path, "rb");
  if (f == NULL) {
    return errno == ENOENT || errno == ENOTDIR ? LE_ERR_NOT_FOUND
                                               : LE_ERR_DEVICE;
  }
  struct stat st;
  if (fstat(fileno(f), &st) != 0 || !S_ISREG(st.st_mode)) goto fail;
  size = (uint64_t)st.st_size;
#endif
  if (offset > size) goto truncated;
  /* UINT64_MAX reads to the end; any other length must lie inside the file —
   * a file shorter than the range it is supposed to hold is damaged, and a
   * digest of whatever happens to be there would be a lie about it. */
  const uint64_t available = size - offset;
  if (length == UINT64_MAX) {
    length = available;
  } else if (length > available) {
    goto truncated;
  }
#if defined(_WIN32)
  if (_fseeki64(f, (__int64)offset, SEEK_SET) != 0) goto fail;
#else
  if (fseeko(f, (off_t)offset, SEEK_SET) != 0) goto fail;
#endif
  {
    le_sha256_ctx ctx;
    le_sha256_init(&ctx);
    uint8_t buf[LE_DIGEST_READ_CHUNK];
    uint64_t left = length;
    while (left > 0) {
      const size_t want =
          left < (uint64_t)sizeof(buf) ? (size_t)left : sizeof(buf);
      const size_t got = fread(buf, 1, want, f);
      if (got != want) {
        /* A read error, or the file shrank underneath us. */
        if (ferror(f)) goto fail;
        goto truncated;
      }
      le_sha256_update(&ctx, buf, got);
      left -= got;
    }
    le_sha256_final(&ctx, out);
  }
  fclose(f);
  return LE_OK;
fail:
  fclose(f);
  return LE_ERR_DEVICE;
truncated:
  fclose(f);
  return LE_ERR_TRUNCATED;
}

int32_t le_fs_rename_noreplace(const char* from, const char* to,
                               int32_t* out_errno) {
  if (from == NULL || from[0] == '\0' || to == NULL || to[0] == '\0' ||
      out_errno == NULL) {
    return LE_ERR_INVALID;
  }
  *out_errno = 0;
#if defined(_WIN32)
  WCHAR wfrom[1024];
  WCHAR wto[1024];
  if (!le_digest_widen(from, wfrom, (int)(sizeof(wfrom) / sizeof(wfrom[0]))) ||
      !le_digest_widen(to, wto, (int)(sizeof(wto) / sizeof(wto[0])))) {
    return LE_ERR_INVALID;
  }
  /* Without MOVEFILE_REPLACE_EXISTING, MoveFileExW refuses a taken name. */
  if (MoveFileExW(wfrom, wto, 0)) return LE_OK;
  const DWORD error = GetLastError();
  *out_errno = (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS)
                   ? EEXIST
                   : (error == ERROR_FILE_NOT_FOUND ||
                      error == ERROR_PATH_NOT_FOUND)
                         ? ENOENT
                         : EIO;
  return LE_ERR_DEVICE;
#elif defined(__linux__) && defined(SYS_renameat2)
  if (syscall(SYS_renameat2, AT_FDCWD, from, AT_FDCWD, to, RENAME_NOREPLACE) ==
      0) {
    return LE_OK;
  }
  /* EINVAL: a filesystem that does not take the flag; ENOSYS: a kernel
   * older than 3.15. Either way the caller has to fall back. */
  if (errno == EINVAL || errno == ENOSYS) return LE_ERR_UNSUPPORTED;
  *out_errno = errno;
  return LE_ERR_DEVICE;
#elif defined(__APPLE__) && defined(RENAME_EXCL)
  if (renamex_np(from, to, RENAME_EXCL) == 0) return LE_OK;
  if (errno == ENOTSUP || errno == EINVAL) return LE_ERR_UNSUPPORTED;
  *out_errno = errno;
  return LE_ERR_DEVICE;
#else
  (void)from;
  (void)to;
  return LE_ERR_UNSUPPORTED;
#endif
}

int32_t le_fs_link(const char* from, const char* to, int32_t* out_errno) {
  if (from == NULL || from[0] == '\0' || to == NULL || to[0] == '\0' ||
      out_errno == NULL) {
    return LE_ERR_INVALID;
  }
  *out_errno = 0;
#if defined(_WIN32)
  WCHAR wfrom[1024];
  WCHAR wto[1024];
  if (!le_digest_widen(from, wfrom, (int)(sizeof(wfrom) / sizeof(wfrom[0]))) ||
      !le_digest_widen(to, wto, (int)(sizeof(wto) / sizeof(wto[0])))) {
    return LE_ERR_INVALID;
  }
  if (CreateHardLinkW(wto, wfrom, NULL)) return LE_OK;
  const DWORD error = GetLastError();
  *out_errno = (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS)
                   ? EEXIST
                   : (error == ERROR_FILE_NOT_FOUND ||
                      error == ERROR_PATH_NOT_FOUND)
                         ? ENOENT
                         : EIO;
  return LE_ERR_DEVICE;
#else
  if (link(from, to) == 0) return LE_OK;
  *out_errno = errno;
  return LE_ERR_DEVICE;
#endif
}

/* Test seam: the paths synced while a trace runs, in the order they were
 * synced. Off by default, so a sync costs one relaxed load more. */
#define LE_FS_TRACE_SLOTS 64
#define LE_FS_TRACE_PATH 512
static _Atomic int g_fs_trace_on = 0;
static _Atomic int g_fs_trace_count = 0;
static char g_fs_trace[LE_FS_TRACE_SLOTS][LE_FS_TRACE_PATH];

static void le_fs_trace(const char* path) {
  if (!atomic_load_explicit(&g_fs_trace_on, memory_order_relaxed)) return;
  const int slot =
      atomic_fetch_add_explicit(&g_fs_trace_count, 1, memory_order_relaxed);
  if (slot < LE_FS_TRACE_SLOTS) {
    snprintf(g_fs_trace[slot], LE_FS_TRACE_PATH, "%s", path);
  }
}

void le_fs_trace_syncs_for_test(int enabled) {
  atomic_store_explicit(&g_fs_trace_on, 0, memory_order_relaxed);
  atomic_store_explicit(&g_fs_trace_count, 0, memory_order_relaxed);
  atomic_store_explicit(&g_fs_trace_on, enabled ? 1 : 0, memory_order_relaxed);
}

int le_fs_synced_for_test(const char* path) {
  int n = atomic_load_explicit(&g_fs_trace_count, memory_order_relaxed);
  if (n > LE_FS_TRACE_SLOTS) n = LE_FS_TRACE_SLOTS;
  for (int i = 0; i < n; ++i) {
    if (strcmp(g_fs_trace[i], path) == 0) return i + 1;
  }
  return 0;
}

int32_t le_fs_sync_dir(const char* path) {
  return le_fs_sync_dir_errno(path, NULL);
}

int32_t le_fs_sync_dir_errno(const char* path, int32_t* out_errno) {
  if (out_errno != NULL) *out_errno = 0;
  if (path == NULL || path[0] == '\0') return LE_ERR_INVALID;
#if defined(_WIN32)
  /* NTFS journals a rename as part of the operation; there is no directory
   * handle to flush the way POSIX needs one. Answer only whether the
   * directory exists, so callers see the same failure for a missing path on
   * every platform. */
  WCHAR wide[1024];
  if (!le_digest_widen(path, wide, (int)(sizeof(wide) / sizeof(wide[0])))) {
    return LE_ERR_INVALID;
  }
  const DWORD attrs = GetFileAttributesW(wide);
  if (attrs == INVALID_FILE_ATTRIBUTES || !(attrs & FILE_ATTRIBUTE_DIRECTORY)) {
    if (out_errno != NULL) {
      *out_errno = attrs == INVALID_FILE_ATTRIBUTES ? ENOENT : ENOTDIR;
    }
    return LE_ERR_DEVICE;
  }
  le_fs_trace(path);
  return LE_OK;
#else
  /* A rename is durable only once the directory that holds the new entry is
   * synced; fsync on the file itself does not cover its name. On vfat the
   * renamed file needs its own sync too (le_fs_sync_file_errno). */
#if defined(O_DIRECTORY)
  const int flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC;
#else
  const int flags = O_RDONLY | O_CLOEXEC;
#endif
  const int fd = open(path, flags);
  if (fd < 0) {
    if (out_errno != NULL) *out_errno = errno;
    return LE_ERR_DEVICE;
  }
  int rc;
  do {
    rc = fsync(fd);
  } while (rc != 0 && errno == EINTR);
  const int sync_errno = errno;
  close(fd);
  if (rc == 0) {
    le_fs_trace(path);
    return LE_OK;
  }
  if (out_errno != NULL) *out_errno = sync_errno;
  return LE_ERR_DEVICE;
#endif
}

int32_t le_fs_sync_file_errno(const char* path, int32_t* out_errno) {
  if (out_errno != NULL) *out_errno = 0;
  if (path == NULL || path[0] == '\0') return LE_ERR_INVALID;
#if defined(_WIN32)
  WCHAR wide[1024];
  if (!le_digest_widen(path, wide, (int)(sizeof(wide) / sizeof(wide[0])))) {
    return LE_ERR_INVALID;
  }
  const HANDLE h = CreateFileW(
      wide, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    if (out_errno != NULL) {
      const DWORD e = GetLastError();
      *out_errno = e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND
                       ? ENOENT
                       : EIO;
    }
    return LE_ERR_DEVICE;
  }
  const BOOL flushed = FlushFileBuffers(h);
  CloseHandle(h);
  if (flushed) {
    le_fs_trace(path);
    return LE_OK;
  }
  if (out_errno != NULL) *out_errno = EIO;
  return LE_ERR_DEVICE;
#else
  /* On vfat a rename leaves the new entry with size 0 and first cluster 0;
   * the file's inode fills them in, and fsync of the file writes it at the
   * entry's new place (fat_file_fsync, then __fat_write_inode). A sync of
   * the directory does not write it (#1801). */
  const int fd = open(path, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    if (out_errno != NULL) *out_errno = errno;
    return LE_ERR_DEVICE;
  }
  int rc;
  do {
    rc = fsync(fd);
  } while (rc != 0 && errno == EINTR);
  const int sync_errno = errno;
  close(fd);
  if (rc == 0) {
    le_fs_trace(path);
    return LE_OK;
  }
  if (out_errno != NULL) *out_errno = sync_errno;
  return LE_ERR_DEVICE;
#endif
}

int32_t le_fs_sync_volume_errno(const char* path, int32_t* out_errno) {
  if (out_errno != NULL) *out_errno = 0;
  if (path == NULL || path[0] == '\0') return LE_ERR_INVALID;
#if defined(_WIN32)
  /* As le_fs_sync_dir: NTFS needs no flush to keep a rename, and there is
   * no volume handle to flush without administrator rights. */
  return le_fs_sync_dir_errno(path, out_errno);
#else
#if defined(O_DIRECTORY)
  const int flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC;
#else
  const int flags = O_RDONLY | O_CLOEXEC;
#endif
  const int fd = open(path, flags);
  if (fd < 0) {
    if (out_errno != NULL) *out_errno = errno;
    return LE_ERR_DEVICE;
  }
  int rc = 0;
#if defined(__linux__)
#if !defined(SYS_syncfs)
#error "le_fs_sync_volume_errno needs syncfs(2): a directory fsync alone loses renamed files on vfat (#1797)"
#endif
  /* Every dirty inode and buffer of the filesystem: on vfat a renamed
   * file's size and first cluster reach its new directory entry only when
   * its inode is written back, which no fsync of the directory does. */
  rc = (int)syscall(SYS_syncfs, fd);
#endif
  /* Then the device's own cache: syncfs flushes it only through a
   * filesystem's sync_fs, and FAT has none, while fsync on any of its files
   * ends with a cache flush. On macOS F_FULLFSYNC is that flush. */
  if (rc == 0) {
#if defined(__APPLE__) && defined(F_FULLFSYNC)
    rc = fcntl(fd, F_FULLFSYNC);
    if (rc != 0) {
      do {
        rc = fsync(fd);
      } while (rc != 0 && errno == EINTR);
    }
#else
    do {
      rc = fsync(fd);
    } while (rc != 0 && errno == EINTR);
#endif
  }
  const int sync_errno = errno;
  close(fd);
  if (rc == 0) return LE_OK;
  if (out_errno != NULL) *out_errno = sync_errno;
  return LE_ERR_DEVICE;
#endif
}
