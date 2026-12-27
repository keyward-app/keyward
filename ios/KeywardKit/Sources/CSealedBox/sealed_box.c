#define __STDC_WANT_LIB_EXT1__ 1
#include "include/sealed_box.h"
#include "tweetnacl.h"
#include <stdlib.h>
#include <string.h>

// From CArgon2.
int blake2b(void *out, size_t outlen, const void *in, size_t inlen, const void *key, size_t keylen);

void randombytes(unsigned char *out, unsigned long long length) { arc4random_buf(out, (size_t)length); }

int sealed_box_open(unsigned char *out, const unsigned char *sealed, size_t length,
                    const unsigned char public_key[32], const unsigned char private_key[32]) {
    if (length < 48 || length > 4096) return -1;
    unsigned char pair[64], nonce[24];
    memcpy(pair, sealed, 32);
    memcpy(pair + 32, public_key, 32);
    if (blake2b(nonce, sizeof nonce, pair, sizeof pair, NULL, 0) != 0) return -1;

    // NaCl's box wants 16 zero bytes before the ciphertext and gives 32 before the plaintext.
    size_t padded = length - 32 + 16;
    unsigned char *box = calloc(1, padded), *plain = calloc(1, padded);
    int status = -1;
    if (box && plain) {
        memcpy(box + 16, sealed + 32, length - 32);
        status = crypto_box_open(plain, box, padded, nonce, sealed, private_key);
        if (status == 0) memcpy(out, plain + 32, length - 48);
        memset_s(plain, padded, 0, padded);
    }
    free(box);
    free(plain);
    return status;
}

int sealed_box_seal(unsigned char *out, const unsigned char *message, size_t length, const unsigned char public_key[32]) {
    if (length > 4096) return -1;
    unsigned char once_public[32], once_private[32], pair[64], nonce[24];
    crypto_box_keypair(once_public, once_private);
    memcpy(pair, once_public, 32);
    memcpy(pair + 32, public_key, 32);
    size_t padded = length + 32;
    unsigned char *box = calloc(1, padded), *plain = calloc(1, padded);
    int status = -1;
    if (box && plain && blake2b(nonce, sizeof nonce, pair, sizeof pair, NULL, 0) == 0) {
        memcpy(plain + 32, message, length);
        status = crypto_box(box, plain, padded, nonce, public_key, once_private);
        if (status == 0) {
            memcpy(out, once_public, 32);
            memcpy(out + 32, box + 16, length + 16);
        }
        memset_s(plain, padded, 0, padded);
    }
    memset_s(once_private, sizeof once_private, 0, sizeof once_private);
    free(box);
    free(plain);
    return status;
}
