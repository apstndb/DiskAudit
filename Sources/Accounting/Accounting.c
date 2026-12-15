#include "Accounting.h"
#include <sys/attr.h>
#include <unistd.h>

// Darwin packs returned attributes at four-byte boundaries. Verify both the
// returned mask and file identity. Missing private size is unknown (DESIGN.md).
int64_t audit_private_size(int dirfd, const char *name, uint64_t inode) {
    struct attrlist request = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_FILEID,
        .forkattr = ATTR_CMNEXT_PRIVATESIZE
    };
    struct __attribute__((packed, aligned(4))) {
        uint32_t length;
        attribute_set_t returned;
        uint64_t file_id;
        off_t private_size;
    } reply = {0};
    if (getattrlistat(dirfd, name, &request, &reply, sizeof(reply),
                      FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW) ||
        reply.length != sizeof(reply) ||
        !(reply.returned.commonattr & ATTR_CMN_FILEID) ||
        !(reply.returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) ||
        reply.file_id != inode) return -1;
    return reply.private_size;
}
