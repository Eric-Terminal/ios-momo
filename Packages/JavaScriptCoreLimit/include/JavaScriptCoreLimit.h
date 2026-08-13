#ifndef JAVASCRIPT_CORE_LIMIT_H
#define JAVASCRIPT_CORE_LIMIT_H

#include <JavaScriptCore/JSContextRef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

void cv_set_js_execution_time_limit(
    JSGlobalContextRef context,
    double seconds,
    bool *did_timeout
);

void cv_clear_js_execution_time_limit(JSGlobalContextRef context);

#ifdef __cplusplus
}
#endif

#endif
