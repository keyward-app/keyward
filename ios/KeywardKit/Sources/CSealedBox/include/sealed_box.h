#ifndef SEALED_BOX_H
#define SEALED_BOX_H
#include <stddef.h>

/// Opens libsodium's `crypto_box_seal`: `out` takes `length - 48` bytes. 0 on success.
int sealed_box_open(unsigned char *out, const unsigned char *sealed, size_t length,
                    const unsigned char public_key[32], const unsigned char private_key[32]);

/// libsodium's `crypto_box_seal`: `out` takes `length + 48` bytes. 0 on success.
int sealed_box_seal(unsigned char *out, const unsigned char *message, size_t length, const unsigned char public_key[32]);
#endif
