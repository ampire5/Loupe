// The macOS SDK ships libarchive and its public ABI stub, without the C headers.
// Declare the read-only subset used by the RAR reader.
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_rar(struct archive *);
int archive_read_support_format_rar5(struct archive *);
int archive_read_open2(struct archive *, void *context, int (*open_cb)(struct archive *, void *),
                       ssize_t (*read_cb)(struct archive *, void *, const void **),
                       int64_t (*skip_cb)(struct archive *, void *, int64_t),
                       int (*close_cb)(struct archive *, void *));
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
const char *archive_error_string(struct archive *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
const wchar_t *archive_entry_pathname_w(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
enum { LOUPE_ARCHIVE_OK = 0, LOUPE_ARCHIVE_EOF = 1 };
