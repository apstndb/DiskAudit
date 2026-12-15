#pragma once
#include <stdint.h>
#include <dirent.h>

// Valid until the next call to readdir on the same directory.
static inline const char *audit_name(const struct dirent *entry) { return entry->d_name; }
int64_t audit_private_size(int dirfd, const char *name, uint64_t inode);
