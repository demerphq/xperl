/* Support for t/inthash.t, which drives the integer hash table in
 * inthash.h directly. The test works on one table at a time, kept in a
 * static, and stores integers as the values.
 */

/* Check iteration even in a non-DEBUGGING build. */
#define INTHASH_CHECK_ITERATION
#include "../../inthash.h"

static INTHASH_t *apitest_inthash;

static INTHASH_t *
apitest_inthash_table(pTHX)
{
    if (!apitest_inthash)
        croak("inthash test has no table");
    return apitest_inthash;
}

/* Returns NULL when the index and entries are consistent, otherwise a
 * description of the first problem found. Every index slot must name an
 * entry in use, carry that entry's tag and be reachable from the key's
 * home slot without crossing an empty slot, and every entry must have
 * exactly one index slot. */
static const char *
apitest_inthash_check(pTHX_ INTHASH_t *table)
{
    const UV slots = (UV)table->mask + 1;
    UV used = 0;
    UV pos;
    U8 *named;
    const char *problem = NULL;

    if (!table->index) {
        UV i, j;
        if (table->items > INTHASH_SCAN_MAX)
            return "a table without an index holds too many entries";
        for (i = 0; i < table->items; ++i) {
            for (j = 0; j < i; ++j)
                if (table->entries[j].key == table->entries[i].key)
                    return "a key appears twice";
        }
        return NULL;
    }
    if (table->items > table->limit)
        return "the index is over its load limit";
    Newxz(named, table->items ? table->items : 1, U8);
    for (pos = 0; pos < slots && !problem; ++pos) {
        const U32 slot = table->index[pos];
        UV entry, hash, probe;

        if (!slot)
            continue;
        used++;
        if ((slot & table->mask) == 0
            || (entry = inthash_slot_entry(table, slot)) >= table->items) {
            problem = "an index slot names an entry not in use";
            break;
        }
        if (named[entry]++) {
            problem = "two index slots name one entry";
            break;
        }
        hash = inthash_hash(table, table->entries[entry].key);
        if ((slot & ~table->mask) != inthash_tag(table, hash)) {
            problem = "an index slot has the wrong tag";
            break;
        }
        for (probe = inthash_home(table, hash); probe != pos;
             probe = (probe + 1) & table->mask) {
            if (!table->index[probe]) {
                problem = "a key lies beyond an empty slot in its probe";
                break;
            }
        }
    }
    Safefree(named);
    if (problem)
        return problem;
    if (used != table->items)
        return "the item count does not match the index";
    if (used == slots)
        return "the index has no empty slot";
    return NULL;
}

/* Returns a key missing from the table whose home slot is empty and whose
 * tag is the bit just above the mask, or 0 if the table has no index. A
 * slot holds an entry number plus one under its tag, so XORing that empty
 * slot with this tag leaves one more than the largest entry number the
 * index can hold, the value a careless candidate test would take for an
 * entry. Every tag occurs among the first 2**32 keys. */
static UV
apitest_inthash_edge_key(INTHASH_t *table)
{
    UV key;

    if (!table->index)
        return 0;
    for (key = 1; ; ++key) {
        const INTHASH_HASH_t hash = inthash_hash(table, key);
        if (inthash_tag(table, hash) == table->mask + 1
            && !table->index[inthash_home(table, hash)]
            && !inthash_find(table, key))
            return key;
    }
}
