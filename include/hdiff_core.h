#ifndef HDIFF_CORE_H
#define HDIFF_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

/* Pass a null-terminated JSON request. The returned JSON is owned by the caller. */
char *hdiff_request(const char *request);
void hdiff_release(char *response);

#ifdef __cplusplus
}
#endif

#endif
