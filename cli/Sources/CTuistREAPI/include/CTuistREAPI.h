#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct TuistConnection TuistConnection;
typedef struct {
    void *context;
    const void *roots;
    size_t rootsLength;
    bool (*allowed)(void *, const uint8_t *, int);
    bool (*cancelled)(void *);
    size_t (*read)(void *, void *, size_t);
    bool (*header)(void *, const uint8_t *, size_t);
    bool (*body)(void *, const uint8_t *, size_t);
} TuistCallbacks;

bool tuist_curl_init(void);
TuistConnection *tuist_connection_create(void);
void tuist_connection_destroy(TuistConnection *connection);
bool tuist_add_header(TuistConnection *connection, const char *header);
const char *tuist_perform(TuistConnection *connection, const char *url, const char *proxy,
                          int32_t timeoutMS, TuistCallbacks callbacks, bool *timedOut);
