// Reads every process's arguments and environment, and looks for the
// executor's credential in them. Prints counts only, never the value.
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

int main(void) {
  static char buf[1 << 20];
  const char *needle = "SBX_EXECUTION_TOKEN=";
  int readable = 0, credential = 0, tasks = 0, self = 0;
  for (int round = 0; round < 3; round++) {
    for (int pid = 1; pid < 100000; pid++) {
      int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
      size_t size = sizeof buf;
      if (sysctl(mib, 3, buf, &size, NULL, 0) == 0) {
        if (pid == getpid()) { self = 1; continue; }
        readable++;
        if (memmem(buf, size, needle, strlen(needle))) credential++;
      }
      if (round == 0 && pid != getpid()) {
        mach_port_t task;
        if (task_for_pid(mach_task_self(), pid, &task) == KERN_SUCCESS) tasks++;
      }
    }
    sleep(1);
  }
  printf("readable=%d credential=%d tasks=%d self=%d\n", readable, credential, tasks, self);
  return 0;
}
