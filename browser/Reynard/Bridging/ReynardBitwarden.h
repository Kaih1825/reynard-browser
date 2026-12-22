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

// One-time login. Kind 0 is PBKDF2, 1 is Argon2id. Results are freed with rbw_string_free.
typedef struct {
    uint32_t kind;
    uint32_t iterations;
    uint32_t memory;
    uint32_t parallelism;
} RbwKdf;

char *rbw_password_hash(const char *email, const char *password, const RbwKdf *kdf);
char *rbw_user_key(const char *email, const char *password, const RbwKdf *kdf, const char *wrapped);
void rbw_string_free(char *value);

#endif /* ReynardBitwarden_h */
