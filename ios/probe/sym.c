// sym <UUID> <offset> ... : names addresses in the system libraries of this OS.
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <stdlib.h>
#include <strings.h>
#include <uuid/uuid.h>
int main(int n, char **v) {
  dlopen("/System/Library/Frameworks/SwiftUI.framework/SwiftUI", RTLD_NOW);
  dlopen("/System/Library/Frameworks/UIKit.framework/UIKit", RTLD_NOW);
  for (int a = 1; a + 1 < n; a += 2) for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const struct mach_header_64 *h = (void *)_dyld_get_image_header(i);
    const struct load_command *c = (void *)(h + 1);
    for (uint32_t k = 0; k < h->ncmds; k++, c = (void *)((char *)c + c->cmdsize)) if (c->cmd == LC_UUID) {
      uuid_string_t s; uuid_unparse(((struct uuid_command *)c)->uuid, s);
      if (strcasecmp(s, v[a])) continue;
      Dl_info d; int ok = dladdr((char *)h + atoll(v[a + 1]), &d);
      printf("%s %s %s %s\n", v[a], v[a + 1], ok ? d.dli_fname : "?", ok && d.dli_sname ? d.dli_sname : "?");
    }
  }
}
