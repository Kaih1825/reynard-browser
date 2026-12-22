//  C interface of build-support/reynard-bitwarden (src/lib.rs).

#ifndef ReynardBitwarden_h
#define ReynardBitwarden_h

#include <stdbool.h>
#include <stdint.h>

typedef struct RbwBridge RbwBridge;
typedef void (*RbwSend)(void *context, const char *json);
typedef void (*RbwRequest)(void *context, uint64_t requestID, const char *kind, const char *userID);

RbwBridge *rbw_new(void *context, RbwSend send, RbwRequest request);
bool rbw_receive(RbwBridge *bridge, const char *json);
void rbw_reply(RbwBridge *bridge, uint64_t requestID, const char *value);
void rbw_free(RbwBridge *bridge);

#endif /* ReynardBitwarden_h */
