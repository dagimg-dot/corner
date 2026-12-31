/* The default sink's volume through libpulse (pipewire-pulse serves it).
 * libpulse runs its threaded mainloop on its own thread; every change of the
 * default sink, or of which sink is default, writes to the eventfd the shell
 * polls, and the shell reads the numbers under the mainloop's lock. */
#include <pulse/pulseaudio.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static pa_threaded_mainloop *ml;
static pa_context *ctx;
static int notify_fd = -1;
static int ready;
static float volume;
static int muted;
static uint32_t output;
static pa_cvolume cvol;
static char sink[256];

static void notify(void) {
    uint64_t one = 1;
    if (notify_fd >= 0) (void)!write(notify_fd, &one, sizeof one);
}

static void on_sink(pa_context *c, const pa_sink_info *i, int eol, void *u) {
    (void)c; (void)u;
    if (eol || !i) return;
    cvol = i->volume;
    volume = (float)pa_cvolume_avg(&i->volume) / (float)PA_VOLUME_NORM;
    muted = i->mute;
    output = i->index;
    notify();
}

static void on_server(pa_context *c, const pa_server_info *i, void *u) {
    (void)u;
    if (!i || !i->default_sink_name) return;
    snprintf(sink, sizeof sink, "%s", i->default_sink_name);
    pa_operation *op = pa_context_get_sink_info_by_name(c, sink, on_sink, NULL);
    if (op) pa_operation_unref(op);
}

static void refresh(pa_context *c) {
    pa_operation *op = pa_context_get_server_info(c, on_server, NULL);
    if (op) pa_operation_unref(op);
}

static void on_event(pa_context *c, pa_subscription_event_type_t t, uint32_t idx, void *u) {
    (void)idx; (void)u;
    unsigned f = t & PA_SUBSCRIPTION_EVENT_FACILITY_MASK;
    if (f == PA_SUBSCRIPTION_EVENT_SINK || f == PA_SUBSCRIPTION_EVENT_SERVER) refresh(c);
}

static void on_state(pa_context *c, void *u) {
    (void)u;
    switch (pa_context_get_state(c)) {
    case PA_CONTEXT_READY: {
        ready = 1;
        pa_context_set_subscribe_callback(c, on_event, NULL);
        pa_operation *op = pa_context_subscribe(c, PA_SUBSCRIPTION_MASK_SINK | PA_SUBSCRIPTION_MASK_SERVER, NULL, NULL);
        if (op) pa_operation_unref(op);
        refresh(c);
        break;
    }
    case PA_CONTEXT_FAILED:
    case PA_CONTEXT_TERMINATED:
        ready = 0;
        notify();
        break;
    default:
        break;
    }
}

static int connect_server(void) {
    ctx = pa_context_new(pa_threaded_mainloop_get_api(ml), "corner");
    if (!ctx) return -1;
    pa_context_set_state_callback(ctx, on_state, NULL);
    return pa_context_connect(ctx, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL);
}

int jd_volume_start(int fd) {
    notify_fd = fd;
    ml = pa_threaded_mainloop_new();
    if (!ml) return -1;
    connect_server(); /* when it fails, jd_volume_reconnect tries again */
    return pa_threaded_mainloop_start(ml);
}

/* Replaces a connection that failed; one still being made is left alone. */
void jd_volume_reconnect(void) {
    pa_threaded_mainloop_lock(ml);
    if (!ctx || !PA_CONTEXT_IS_GOOD(pa_context_get_state(ctx))) {
        if (ctx) pa_context_unref(ctx);
        connect_server();
    }
    pa_threaded_mainloop_unlock(ml);
}

void jd_volume_get(float *v, int *m, int *r, uint32_t *o) {
    pa_threaded_mainloop_lock(ml);
    *v = volume;
    *m = muted;
    *r = ready;
    *o = output;
    pa_threaded_mainloop_unlock(ml);
}

/* Sets the volume (0..1, capped at 100%) keeping the channel balance. */
void jd_volume_set(float v) {
    if (v < 0) v = 0;
    if (v > 1) v = 1;
    pa_threaded_mainloop_lock(ml);
    if (ready && sink[0] && cvol.channels > 0) {
        pa_cvolume cv = cvol;
        pa_cvolume_scale(&cv, (pa_volume_t)(v * PA_VOLUME_NORM + 0.5f));
        pa_operation *op = pa_context_set_sink_volume_by_name(ctx, sink, &cv, NULL, NULL);
        if (op) pa_operation_unref(op);
        if (muted && v > 0) {
            op = pa_context_set_sink_mute_by_name(ctx, sink, 0, NULL, NULL);
            if (op) pa_operation_unref(op);
        }
    }
    pa_threaded_mainloop_unlock(ml);
}

void jd_volume_toggle_mute(void) {
    pa_threaded_mainloop_lock(ml);
    if (ready && sink[0]) {
        pa_operation *op = pa_context_set_sink_mute_by_name(ctx, sink, !muted, NULL, NULL);
        if (op) pa_operation_unref(op);
    }
    pa_threaded_mainloop_unlock(ml);
}
