// C interface of the juicesearch Rust library (fuzzy file-name search with nucleo).
#include <stdint.h>
#include <stddef.h>

typedef struct JSIndex JSIndex;

/// Builds an index from newline-separated relative paths. Free with js_index_free.
JSIndex *js_index_new(const uint8_t *buf, size_t len);
void js_index_free(JSIndex *index);
uint32_t js_index_len(const JSIndex *index);

/// Fuzzy-matches `query` (UTF-8, NUL-terminated, fzf syntax: 'exact ^prefix suffix$ !not).
/// Writes up to `limit` best item positions and scores, best first. Returns how many
/// were written; `total` receives the number of matching items.
uint32_t js_search(const JSIndex *index, const char *query, uint32_t limit,
                   uint32_t *out_items, uint32_t *out_scores, uint32_t *total);
