/* Ends a take and waits for its files, which the app does by polling. */
#ifndef SEGNO_TEST_PERF_DISARM_H
#define SEGNO_TEST_PERF_DISARM_H

#include "engine_core.h"

static int32_t perf_disarm(le_engine* e) {
  const int32_t rc = le_perf_disarm(e);
  if (rc == LE_OK) le_perf_finish(e);
  return rc;
}

#endif /* SEGNO_TEST_PERF_DISARM_H */
