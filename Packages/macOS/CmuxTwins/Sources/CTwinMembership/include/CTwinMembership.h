// Exposes <membership.h> (mbr_uuid_to_id, ID_TYPE_UID, ID_TYPE_GID) to Swift for the
// code-directory ACL check: Swift's Darwin module does not import this header.
#pragma once
#include <membership.h>
