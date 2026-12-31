#include <os/log.h>
#include <execinfo.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <stdint.h>
#include <time.h>
extern void _os_log_impl(void *dso, os_log_t log, os_log_type_t type, const char *format, uint8_t *buf, uint32_t size);
extern void _os_log_fault_impl(void *dso, os_log_t log, os_log_type_t type, const char *format, uint8_t *buf, uint32_t size);
extern void os_log_with_args(os_log_t log, os_log_type_t type, const char *format, va_list args, void *ra);
static void note(const char *via, int type, const char *f) {
  if (getenv("PROBE_ALL")) fprintf(stderr, "LOG %s %d %s\n", via, type, f ? f : "-");
  if (!f || !strstr(f, "nvalid frame")) return;
  const char *p = getenv("PROBE_TRACE"); FILE *o = fopen(p ? p : "/dev/stderr", "a"); if (!o) return;
  void *b[60]; int n = backtrace(b, 60); char **s = backtrace_symbols(b, n);
  fprintf(o, "HIT %ld %s type %d %s\n", (long)time(0), via, type, f);
  for (int i = 0; i < n; i++) fprintf(o, "  %s\n", s[i]);
  free(s); fclose(o);
}
static void a(void *d, os_log_t l, os_log_type_t t, const char *f, uint8_t *b, uint32_t z) { note("impl", t, f); _os_log_impl(d, l, t, f, b, z); }
static void c(void *d, os_log_t l, os_log_type_t t, const char *f, uint8_t *b, uint32_t z) { note("fault", t, f); _os_log_fault_impl(d, l, t, f, b, z); }
static void e(os_log_t l, os_log_type_t t, const char *f, va_list v, void *r) { note("args", t, f); os_log_with_args(l, t, f, v, r); }
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *n, *o; } hooks[] = { {(void*)a, (void*)_os_log_impl}, {(void*)c, (void*)_os_log_fault_impl}, {(void*)e, (void*)os_log_with_args} };
