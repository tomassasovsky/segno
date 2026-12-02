/*
 * rtprobe.h — TEMPORARY investigation of the audio-thread page fault in
 * test_audio_thread_takes_no_page_faults_with_track_jobs (SEG-109). Debug
 * branch only; never merged.
 *
 * Samples every page fault the audio thread takes inside le_engine_process
 * with a per-thread perf software event (IP, data address, callchain), and
 * resolves both addresses against /proc/self/maps and the binary's symbols
 * at the end of the run.
 */
#ifndef SEGNO_TEST_RTPROBE_H
#define SEGNO_TEST_RTPROBE_H

#include <link.h> /* dl_iterate_phdr */
#include <linux/perf_event.h>
#include <sys/ioctl.h>
#include <sys/utsname.h>

#define RTP_MAX 64
#define RTP_CHAIN 12
#define RTP_RING_PAGES 64

typedef struct rtp_sample {
  int run;
  long block;
  uint64_t ip;
  uint64_t addr;
  uint32_t tid;
  int nchain;
  uint64_t chain[RTP_CHAIN];
} rtp_sample;

/* All probe state lives in one mapping of its own, so the probe adds no
 * .bss the control thread writes between runs (one pointer, set before the
 * first fork). */
typedef struct rtp_state {
  rtp_sample s[RTP_MAX];
  int n;
  int run;
  int keep_run; /* only this run's samples are kept (0: none) */
  const char* run_name[16];
} rtp_state;
static rtp_state* g_rtps = NULL;
#define g_rtp (g_rtps->s)
#define g_rtp_n (g_rtps->n)
#define g_rtp_run (g_rtps->run)
#define g_rtp_run_name (g_rtps->run_name)
static void rtp_init(void) {
  if (g_rtps != NULL) return;
  g_rtps = (rtp_state*)mmap(NULL, sizeof(rtp_state), PROT_READ | PROT_WRITE,
                            MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  memset(g_rtps, 0, sizeof(*g_rtps));
}

typedef struct rtp_perf {
  int fd;
  void* ring;
  size_t ring_bytes;
} rtp_perf;

static void rtp_perf_open(rtp_perf* p) {
  p->fd = -1;
  p->ring = NULL;
  struct perf_event_attr pa;
  memset(&pa, 0, sizeof(pa));
  pa.size = sizeof(pa);
  pa.type = PERF_TYPE_SOFTWARE;
  pa.config = PERF_COUNT_SW_PAGE_FAULTS;
  pa.sample_period = 1;
  pa.sample_type = PERF_SAMPLE_IP | PERF_SAMPLE_TID | PERF_SAMPLE_ADDR |
                   PERF_SAMPLE_CALLCHAIN;
  pa.sample_max_stack = RTP_CHAIN;
  pa.disabled = 1;
  pa.exclude_hv = 1;
  pa.wakeup_events = 1;
  const int fd = (int)syscall(SYS_perf_event_open, &pa, 0, -1, -1, 0);
  if (fd < 0) {
    fprintf(stderr, "rtprobe: perf_event_open failed (errno %d)\n", errno);
    return;
  }
  const size_t page = (size_t)sysconf(_SC_PAGESIZE);
  p->ring_bytes = (1 + RTP_RING_PAGES) * page;
  p->ring = mmap(NULL, p->ring_bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (p->ring == MAP_FAILED) {
    fprintf(stderr, "rtprobe: perf mmap failed (errno %d)\n", errno);
    p->ring = NULL;
    close(fd);
    return;
  }
  p->fd = fd;
}

static void rtp_perf_close(rtp_perf* p) {
  if (p->fd < 0) return;
  munmap(p->ring, p->ring_bytes);
  close(p->fd);
  p->fd = -1;
}

static inline void rtp_enable(rtp_perf* p) {
  if (p->fd >= 0) ioctl(p->fd, PERF_EVENT_IOC_ENABLE, 0);
}
static inline void rtp_disable(rtp_perf* p) {
  if (p->fd >= 0) ioctl(p->fd, PERF_EVENT_IOC_DISABLE, 0);
}

/* Drains the ring; keeps the samples when [keep] (a block that faulted). */
static void rtp_drain(rtp_perf* p, int keep, long block) {
  if (p->fd < 0) return;
  struct perf_event_mmap_page* m = (struct perf_event_mmap_page*)p->ring;
  const size_t page = (size_t)sysconf(_SC_PAGESIZE);
  unsigned char* data = (unsigned char*)p->ring + page;
  const uint64_t size = (uint64_t)RTP_RING_PAGES * page;
  uint64_t head = __atomic_load_n(&m->data_head, __ATOMIC_ACQUIRE);
  uint64_t tail = m->data_tail;
  while (tail < head) {
    struct perf_event_header h;
    for (size_t i = 0; i < sizeof(h); ++i)
      ((unsigned char*)&h)[i] = data[(tail + i) % size];
    if (h.size == 0) break;
    if (keep && g_rtps->keep_run == g_rtp_run && h.type == PERF_RECORD_SAMPLE &&
        g_rtp_n < RTP_MAX) {
      uint64_t w[3 + 1 + RTP_CHAIN + 64];
      const size_t words = (h.size - sizeof(h)) / 8;
      const size_t n = words < sizeof(w) / 8 ? words : sizeof(w) / 8;
      for (size_t i = 0; i < n * 8; ++i)
        ((unsigned char*)w)[i] = data[(tail + sizeof(h) + i) % size];
      rtp_sample* s = &g_rtp[g_rtp_n++];
      memset(s, 0, sizeof(*s));
      s->run = g_rtp_run;
      s->block = block;
      s->ip = w[0];
      s->tid = (uint32_t)(w[1] >> 32);
      s->addr = w[2];
      const uint64_t nr = n > 3 ? w[3] : 0;
      for (uint64_t i = 0; i < nr && i < RTP_CHAIN && 4 + i < n; ++i)
        s->chain[s->nchain++] = w[4 + i];
    }
    tail += h.size;
  }
  __atomic_store_n(&m->data_tail, tail, __ATOMIC_RELEASE);
}

/* The maps line holding [a], into [out]. */
static void rtp_maps_line(uint64_t a, char* out, size_t cap) {
  snprintf(out, cap, "(not mapped)");
  FILE* f = fopen("/proc/self/maps", "r");
  if (f == NULL) return;
  char line[512];
  while (fgets(line, sizeof(line), f) != NULL) {
    unsigned long lo = 0, hi = 0;
    if (sscanf(line, "%lx-%lx", &lo, &hi) == 2 && a >= lo && a < hi) {
      line[strcspn(line, "\n")] = 0;
      snprintf(out, cap, "%s", line);
      break;
    }
  }
  fclose(f);
}

typedef struct rtp_find {
  uint64_t a;
  uint64_t bias;
  const char* name;
  int found;
} rtp_find;

static int rtp_phdr_cb(struct dl_phdr_info* info, size_t sz, void* arg) {
  (void)sz;
  rtp_find* q = (rtp_find*)arg;
  for (int i = 0; i < info->dlpi_phnum; ++i) {
    const ElfW(Phdr)* ph = &info->dlpi_phdr[i];
    if (ph->p_type != PT_LOAD) continue;
    const uint64_t lo = info->dlpi_addr + ph->p_vaddr;
    const uint64_t hi = lo + ph->p_memsz;
    if (q->a >= lo && q->a < hi) {
      q->bias = info->dlpi_addr;
      q->name = info->dlpi_name;
      q->found = 1;
      return 1;
    }
  }
  return 0;
}

/* Symbol of [a] in the main executable, by nm (only after the audio runs:
 * popen forks). */
static void rtp_symbol(uint64_t a, char* out, size_t cap) {
  rtp_find q = {a, 0, NULL, 0};
  dl_iterate_phdr(rtp_phdr_cb, &q);
  if (!q.found) {
    snprintf(out, cap, "?");
    return;
  }
  const uint64_t v = a - q.bias;
  if (q.name != NULL && q.name[0] != '\0') {
    snprintf(out, cap, "%s+0x%llx", q.name, (unsigned long long)v);
    return;
  }
  char cmd[128];
  snprintf(cmd, sizeof(cmd), "nm -n --defined-only /proc/%d/exe", (int)getpid());
  FILE* f = popen(cmd, "r");
  if (f == NULL) {
    snprintf(out, cap, "exe+0x%llx", (unsigned long long)v);
    return;
  }
  char line[512];
  char best[256] = "?";
  unsigned long long best_v = 0;
  while (fgets(line, sizeof(line), f) != NULL) {
    unsigned long long sv = 0;
    char t = 0;
    char name[256];
    if (sscanf(line, "%llx %c %255s", &sv, &t, name) == 3 && sv <= v &&
        sv >= best_v) {
      best_v = sv;
      snprintf(best, sizeof(best), "%s [%c]", name, t);
    }
  }
  pclose(f);
  snprintf(out, cap, "exe+0x%llx = %s+0x%llx", (unsigned long long)v, best,
           (unsigned long long)(v - best_v));
}

static void rtp_report(void) {
  printf("rtprobe: %d sampled faults on the audio thread\n", g_rtp_n);
  for (int i = 0; i < g_rtp_n; ++i) {
    const rtp_sample* s = &g_rtp[i];
    char m[512], sym[512];
    printf("rtprobe: fault %d: run %d (%s), block %ld, tid %u\n", i, s->run,
           g_rtp_run_name[s->run & 15] ? g_rtp_run_name[s->run & 15] : "?", s->block,
           s->tid);
    rtp_maps_line(s->addr, m, sizeof(m));
    rtp_symbol(s->addr, sym, sizeof(sym));
    printf("rtprobe:   addr 0x%llx  %s\nrtprobe:     map %s\n",
           (unsigned long long)s->addr, sym, m);
    rtp_maps_line(s->ip, m, sizeof(m));
    rtp_symbol(s->ip, sym, sizeof(sym));
    printf("rtprobe:   ip   0x%llx  %s\nrtprobe:     map %s\n",
           (unsigned long long)s->ip, sym, m);
    for (int k = 0; k < s->nchain; ++k) {
      if (s->chain[k] >= (uint64_t)-4095) {
        printf("rtprobe:   chain[%d] context 0x%llx\n", k,
               (unsigned long long)s->chain[k]);
        continue;
      }
      rtp_symbol(s->chain[k], sym, sizeof(sym));
      printf("rtprobe:   chain[%d] 0x%llx %s\n", k,
             (unsigned long long)s->chain[k], sym);
    }
  }
  fflush(stdout);
}

static void rtp_cat(const char* path) {
  FILE* f = fopen(path, "r");
  if (f == NULL) {
    printf("rtprobe: %s: unreadable\n", path);
    return;
  }
  char line[512];
  int n = 0;
  while (fgets(line, sizeof(line), f) != NULL && n++ < 12) {
    printf("rtprobe: %s: %s", path, line);
  }
  fclose(f);
}

/* The exe's own lines of /proc/self/maps, and the anonymous mapping right
 * after its last one. */
static void rtp_exe_maps(void) {
  char exe[512] = {0};
  const ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n <= 0) return;
  FILE* f = fopen("/proc/self/maps", "r");
  if (f == NULL) return;
  char line[512];
  int after = 0;
  while (fgets(line, sizeof(line), f) != NULL) {
    if (strstr(line, exe) != NULL) {
      printf("rtprobe: exe map %s", line);
      after = 1;
    } else if (after) {
      printf("rtprobe: next    %s", line);
      after = 0;
    }
  }
  fclose(f);
}

static void rtp_env(void) {
  struct utsname u;
  if (uname(&u) == 0) printf("rtprobe: kernel %s %s\n", u.release, u.version);
  rtp_cat("/sys/kernel/mm/transparent_hugepage/enabled");
  rtp_cat("/sys/kernel/mm/transparent_hugepage/defrag");
  rtp_cat("/proc/sys/kernel/numa_balancing");
  rtp_cat("/proc/sys/kernel/perf_event_paranoid");
  rtp_cat("/proc/swaps");
  rtp_cat("/proc/meminfo");
  struct rlimit rl;
  if (getrlimit(RLIMIT_MEMLOCK, &rl) == 0)
    printf("rtprobe: RLIMIT_MEMLOCK %llu\n", (unsigned long long)rl.rlim_cur);
  printf("rtprobe: &le_test_trk_jobs_blocks %p\n",
         (void*)&le_test_trk_jobs_blocks);
  char m[512];
  rtp_maps_line((uint64_t)(uintptr_t)&le_test_trk_jobs_blocks, m, sizeof(m));
  printf("rtprobe:   map %s\n", m);
  rtp_exe_maps();
  fflush(stdout);
}

static int rtp_flag(const char* name) {
  const char* v = getenv(name);
  return v != NULL && v[0] == '1';
}

/* A candidate fix: write-populate the anonymous rw-p mapping that directly
 * follows a writable mapping of the executable (its .bss past the file). */
static void rtp_populate_exe_bss(void) {
  char exe[512] = {0};
  const ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n <= 0) return;
  FILE* f = fopen("/proc/self/maps", "r");
  if (f == NULL) return;
  char line[512];
  unsigned long prev_hi = 0;
  int prev_rw_exe = 0;
  while (fgets(line, sizeof(line), f) != NULL) {
    unsigned long lo = 0, hi = 0;
    char perms[8] = {0};
    char path[256] = {0};
    const int got =
        sscanf(line, "%lx-%lx %7s %*s %*s %*s %255s", &lo, &hi, perms, path);
    if (got < 3) continue;
    if (got == 3 && prev_rw_exe && lo == prev_hi && perms[0] == 'r' &&
        perms[1] == 'w') {
      const int r = madvise((void*)lo, hi - lo, 23 /* MADV_POPULATE_WRITE */);
      printf("rtprobe: populated exe bss %lx-%lx (%d)\n", lo, hi, r);
    }
    prev_rw_exe = got == 4 && strcmp(path, exe) == 0 && perms[1] == 'w';
    prev_hi = hi;
  }
  fclose(f);
}

#endif /* SEGNO_TEST_RTPROBE_H */
