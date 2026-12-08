/*
 * pressViewer — minimal declarations for the libarchive that ships with macOS.
 *
 * The macOS SDK exposes `/usr/lib/libarchive.2.dylib` (via libarchive.2.tbd) but no public
 * headers, so we declare only the subset of the C API that pressViewer uses. libarchive keeps a
 * stable C ABI, so declaring a subset is safe.
 *
 * libarchive is distributed under the BSD 2-Clause license (see THIRD_PARTY.md).
 */
#ifndef PRESSVIEWER_LIBARCHIVE_H
#define PRESSVIEWER_LIBARCHIVE_H

#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>
#include <time.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct archive archive;
typedef struct archive_entry archive_entry;

/* Return codes (archive.h) */
#define ARCHIVE_OK      0
#define ARCHIVE_EOF     1
#define ARCHIVE_RETRY   (-10)
#define ARCHIVE_WARN    (-20)
#define ARCHIVE_FAILED  (-25)
#define ARCHIVE_FATAL   (-30)

/* File type bits (archive_entry.h) */
#define AE_IFMT    0170000
#define AE_IFREG   0100000
#define AE_IFLNK   0120000
#define AE_IFSOCK  0140000
#define AE_IFCHR   0020000
#define AE_IFBLK   0060000
#define AE_IFDIR   0040000
#define AE_IFIFO   0010000

/* Reading */
archive *archive_read_new(void);
int archive_read_support_filter_all(archive *a);
int archive_read_support_format_all(archive *a);
int archive_read_open_filename(archive *a, const char *filename, size_t block_size);
int archive_read_add_passphrase(archive *a, const char *passphrase);
int archive_read_next_header(archive *a, archive_entry **entry);
ssize_t archive_read_data(archive *a, void *buff, size_t len);
int archive_read_data_into_fd(archive *a, int fd);
int archive_read_data_skip(archive *a);
int archive_read_free(archive *a);
const char *archive_error_string(archive *a);
const char *archive_version_string(void);
const char *archive_format_name(archive *a);
int archive_filter_count(archive *a);
const char *archive_filter_name(archive *a, int n);
int archive_read_has_encrypted_entries(archive *a);

/* Entries */
const char *archive_entry_pathname(archive_entry *e);
const char *archive_entry_pathname_utf8(archive_entry *e);
const char *archive_entry_symlink(archive_entry *e);
const char *archive_entry_hardlink(archive_entry *e);
int64_t archive_entry_size(archive_entry *e);
mode_t archive_entry_filetype(archive_entry *e);
mode_t archive_entry_perm(archive_entry *e);
time_t archive_entry_mtime(archive_entry *e);
int archive_entry_mtime_is_set(archive_entry *e);
int archive_entry_is_encrypted(archive_entry *e);
int archive_entry_is_data_encrypted(archive_entry *e);

#ifdef __cplusplus
}
#endif

#endif /* PRESSVIEWER_LIBARCHIVE_H */
