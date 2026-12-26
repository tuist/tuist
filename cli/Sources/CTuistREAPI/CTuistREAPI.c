#include "CTuistREAPI.h"
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <curl/curl.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

struct TuistConnection {
    CURL *handle;
    struct curl_slist *headers;
    // Reused SSL contexts may outlive a single perform call.
    TuistCallbacks tls;
};

bool tuist_curl_init(void) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT) != CURLE_OK) return false;
    const curl_version_info_data *info = curl_version_info(CURLVERSION_NOW);
    // SSL_CTX_FUNCTION receives a backend-specific pointer. Never cast a Schannel context.
    return (info->features & CURL_VERSION_HTTP2) && info->ssl_version &&
           strncmp(info->ssl_version, "OpenSSL/", 8) == 0;
}

TuistConnection *tuist_connection_create(void) {
    TuistConnection *connection = calloc(1, sizeof(*connection));
    if (connection && !(connection->handle = curl_easy_init())) {
        free(connection);
        return NULL;
    }
    return connection;
}

void tuist_connection_destroy(TuistConnection *connection) {
    curl_easy_cleanup(connection->handle);
    curl_slist_free_all(connection->headers);
    free(connection);
}

bool tuist_add_header(TuistConnection *connection, const char *header) {
    struct curl_slist *list = curl_slist_append(connection->headers, header);
    if (!list) return false;
    connection->headers = list;
    return true;
}

// Keep OpenSSL chain verification and curl's hostname check. Inspect the constructed
// chain, including anchors omitted by the peer, before either CONNECT or POST.
static int verify_chain(X509_STORE_CTX *store, void *arg) {
    TuistCallbacks *callbacks = arg;
    if (!callbacks->context || X509_verify_cert(store) != 1) return 0;
    STACK_OF(X509) *chain = X509_STORE_CTX_get0_chain(store);
    for (int i = 0; i < sk_X509_num(chain); i++) {
        unsigned char *der = NULL;
        int length = i2d_X509(sk_X509_value(chain, i), &der);
        bool allowed = length > 0 && callbacks->allowed(callbacks->context, der, length);
        OPENSSL_free(der);
        if (!allowed) {
            X509_STORE_CTX_set_error(store, X509_V_ERR_CERT_REJECTED);
            return 0;
        }
    }
    return sk_X509_num(chain) > 0;
}

static CURLcode configure_tls(CURL *handle, void *context, void *arg) {
    (void)handle;
    TuistCallbacks *callbacks = arg;
    SSL_CTX_set_cert_verify_callback(context, verify_chain, callbacks);
    if (!callbacks->rootsLength) return CURLE_OK;
    if (callbacks->rootsLength > INT_MAX) return CURLE_SSL_CACERT_BADFILE;
    BIO *bio = BIO_new_mem_buf(callbacks->roots, (int)callbacks->rootsLength);
    if (!bio) return CURLE_OUT_OF_MEMORY;
    X509_STORE *store = SSL_CTX_get_cert_store(context);
    X509 *cert;
    bool loaded = false;
    while ((cert = PEM_read_bio_X509(bio, NULL, NULL, NULL))) {
        loaded = X509_STORE_add_cert(store, cert) == 1;
        X509_free(cert);
        if (!loaded) {
            BIO_free(bio);
            return CURLE_SSL_CACERT_BADFILE;
        }
    }
    BIO_free(bio);
    ERR_clear_error();
    if (!loaded) {
        const unsigned char *bytes = callbacks->roots;
        cert = d2i_X509(NULL, &bytes, (long)callbacks->rootsLength);
        loaded = cert && X509_STORE_add_cert(store, cert) == 1;
        X509_free(cert);
    }
    return loaded ? CURLE_OK : CURLE_SSL_CACERT_BADFILE;
}

static int progress(void *arg, curl_off_t a, curl_off_t b, curl_off_t c, curl_off_t d) {
    (void)a; (void)b; (void)c; (void)d;
    TuistCallbacks *callbacks = arg;
    return callbacks->cancelled(callbacks->context);
}

static size_t read_request(char *buffer, size_t size, size_t count, void *arg) {
    TuistCallbacks *callbacks = arg;
    size_t n = callbacks->read(callbacks->context, buffer, size * count);
    return n <= size * count ? n : CURL_READFUNC_ABORT;
}

static size_t read_header(char *buffer, size_t size, size_t count, void *arg) {
    TuistCallbacks *callbacks = arg;
    return callbacks->header(callbacks->context, (const uint8_t *)buffer, size * count) ? size * count : 0;
}

static size_t read_body(char *buffer, size_t size, size_t count, void *arg) {
    TuistCallbacks *callbacks = arg;
    return callbacks->body(callbacks->context, (const uint8_t *)buffer, size * count) ? size * count : 0;
}

#define SET(option, value) do { code = curl_easy_setopt(handle, CURLOPT_##option, value); if (code) goto done; } while (0)

const char *tuist_perform(TuistConnection *connection, const char *url, const char *proxy,
                          int32_t timeoutMS, TuistCallbacks callbacks, bool *timedOut) {
    CURL *handle = connection->handle;
    CURLcode code;
    connection->tls = callbacks;
    SET(URL, url);
    SET(HTTP_VERSION, (long)CURL_HTTP_VERSION_2_PRIOR_KNOWLEDGE);
    SET(PROXY, proxy);
    SET(NOPROXY, "");
    SET(HTTPPROXYTUNNEL, 1L);
    SET(SUPPRESS_CONNECT_HEADERS, 1L);
    SET(SSL_OPTIONS, (long)CURLSSLOPT_NATIVE_CA);
    SET(PROXY_SSL_OPTIONS, (long)CURLSSLOPT_NATIVE_CA);
    SET(SSL_CTX_FUNCTION, configure_tls);
    SET(SSL_CTX_DATA, &connection->tls);
    SET(CA_CACHE_TIMEOUT, 0L);
    SET(TIMEOUT_MS, (long)timeoutMS);
    SET(POST, 1L);
    SET(HTTPHEADER, connection->headers);
    SET(READFUNCTION, read_request);
    SET(READDATA, &callbacks);
    SET(HEADERFUNCTION, read_header);
    SET(HEADERDATA, &callbacks);
    SET(WRITEFUNCTION, read_body);
    SET(WRITEDATA, &callbacks);
    SET(NOPROGRESS, 0L);
    SET(XFERINFOFUNCTION, progress);
    SET(XFERINFODATA, &callbacks);
    code = curl_easy_perform(handle);
done:
    memset(&connection->tls, 0, sizeof(connection->tls));
    *timedOut = code == CURLE_OPERATION_TIMEDOUT;
    curl_easy_reset(handle);
    curl_slist_free_all(connection->headers);
    connection->headers = NULL;
    return code ? curl_easy_strerror(code) : NULL;
}
