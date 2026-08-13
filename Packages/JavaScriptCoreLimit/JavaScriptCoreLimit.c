#include "JavaScriptCoreLimit.h"

typedef bool (*JSShouldTerminateCallback)(JSContextRef context, void *user_context);

extern void JSContextGroupSetExecutionTimeLimit(
    JSContextGroupRef group,
    double limit,
    JSShouldTerminateCallback callback,
    void *user_context
);

extern void JSContextGroupClearExecutionTimeLimit(JSContextGroupRef group);

static bool cv_script_should_terminate(JSContextRef context, void *user_context) {
    (void)context;
    if (user_context != NULL) {
        *((bool *)user_context) = true;
    }
    return true;
}

void cv_set_js_execution_time_limit(
    JSGlobalContextRef context,
    double seconds,
    bool *did_timeout
) {
    JSContextGroupSetExecutionTimeLimit(
        JSContextGetGroup(context),
        seconds,
        cv_script_should_terminate,
        did_timeout
    );
}

void cv_clear_js_execution_time_limit(JSGlobalContextRef context) {
    JSContextGroupClearExecutionTimeLimit(JSContextGetGroup(context));
}
