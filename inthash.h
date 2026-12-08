/*    inthash.h
 *
 *    Copyright (C) 2026 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 */

/* A hash table keyed by integers, usually addresses, for code that maps
 * objects to data without the cost of string keys. It replaces the
 * separately chained pointer tables that core and several XS modules
 * carry, which allocate every entry.
 *
 * The entries sit in a dense array in insertion order, apart from
 * deletions, which move the last entry into the gap. A table of up to
 * INTHASH_SCAN_MAX entries has nothing else: lookups scan the entries,
 * which for one or two keys is cheaper than hashing. A larger table adds an
 * index, open addressed with linear probing. Each index slot is 32 bits:
 * the low bits hold the entry number plus one and the spare high bits a
 * tag from the key's hash. Most probes that reach another key are
 * rejected on the tag without loading its entry, and a lookup of a
 * missing key usually touches only the index.
 *
 * Storing and deleting allocate nothing unless an array grows. Deletion
 * shifts the rest of the probe run back over the emptied index slot
 * rather than leaving a tombstone, so a table that stores and deletes for
 * ever keeps short probes without rebuilding. Clearing a table that has
 * grown large after a much smaller last use frees its arrays, so a table
 * reused for many small jobs does not keep the memory of one big one.
 *
 * The functions are static inline and depend only on perl.h. An XS module
 * should use this file where the perl provides it. To also run on perls
 * that lack it, the module can bundle a copy for those alone, with the
 * INTHASH_ and inthash_ prefixes and the include guard renamed and the
 * panic diagnostics, which only this perl's catalog defines, replaced by
 * plain croaks. INTHASH_INLINE can be defined first to change how the
 * functions are declared.
 *
 * Usage rules:
 *
 *  - An entry pointer from inthash_find, inthash_lvalue or inthash_store
 *    stays valid only until the next change to the table's keys: storing
 *    a new key, deleting, clearing or freeing it. Changing the value of an
 *    existing key moves nothing.
 *  - While iterating, the caller can change values, including through the
 *    entry it was given, and can delete the entry the iterator returned
 *    last. Any other change to the keys is an error. DEBUGGING builds
 *    check this, as do modules that define INTHASH_CHECK_ITERATION before
 *    including this file.
 *  - The table does not own its values. A caller that keeps references in
 *    it releases them before inthash_clear or inthash_free.
 *  - A thread clone rebuilds the table by iterating the original, since
 *    cloned keys are usually new addresses.
 */

#ifndef PERL_INTHASH_H_
#define PERL_INTHASH_H_

#if defined(DEBUGGING) && !defined(INTHASH_CHECK_ITERATION)
#  define INTHASH_CHECK_ITERATION
#endif

#ifndef INTHASH_INLINE
#  define INTHASH_INLINE PERL_STATIC_INLINE
#endif

/* Keeps a rarely taken path out of its callers, so they stay small. */
#ifndef INTHASH_NOINLINE
#  if defined(__GNUC__) || defined(__clang__)
#    define INTHASH_NOINLINE __attribute__((noinline, unused))
#  elif defined(_MSC_VER)
#    define INTHASH_NOINLINE __declspec(noinline)
#  else
#    define INTHASH_NOINLINE
#  endif
#endif

typedef struct inthash_entry {
    UV          key;
    void        *value;
} INTHASH_ENTRY_t;

typedef struct inthash {
    U32         *index;         /* 2**bits slots, 0 is empty; NULL while small */
    INTHASH_ENTRY_t *entries;
    UV          items;          /* entries in use */
    UV          allocated;      /* entries allocated */
    UV          limit;          /* rebuild the index before items exceed this;
                                 * without an index, the size reserved */
    UV          seed;
    U32         mask;           /* index slots - 1 */
    U32         high;           /* ~mask, the tag bits of a slot */
    U32         bits;           /* log2 of the index slots */
    U32         shift;          /* picks the home slot from the hash */
    U32         generation;     /* counts added and removed keys */
    U8          small_clears;   /* clears in a row that used little of the index */
} INTHASH_t;

typedef struct inthash_iter {
    INTHASH_t   *table;
    UV          next;           /* entry to examine next */
    UV          last_key;       /* key of the entry returned last */
    U32         generation;     /* the table's, as last checked */
    bool        have_last;
} INTHASH_ITER_t;

/* Up to this many entries, lookups scan the entries and there is no
 * index. Probing an index costs about as much as scanning two entries,
 * so a larger scan pays only when lookups hit the same position each
 * time; when the position varies, the exit mispredicts. */
#ifndef INTHASH_SCAN_MAX
#  define INTHASH_SCAN_MAX 2
#endif

/* An index starts at 64 slots, room for 48 entries. With fewer slots,
 * two keys of a three-key table share a home slot about one time in
 * five, and when lookups alternate between keys the extra probe
 * mispredicts. At 64 slots that drops to about one in twenty, for 256
 * bytes of index. */
#define INTHASH_MIN_BITS 6

/* The index can grow to 2**31 slots, so a table holds at most about
 * 1.6 billion entries. */
#define INTHASH_MAX_BITS 31

/* Clearing frees the arrays of a table whose index has more slots than
 * this after INTHASH_SHRINK_AFTER uses in a row, each filling at most a
 * sixteenth of them. Waiting for several keeps a stream that alternates
 * large and small jobs from rebuilding the large table every time. */
#ifndef INTHASH_KEEP_SLOTS
#  define INTHASH_KEEP_SLOTS 4096
#endif
#ifndef INTHASH_SHRINK_AFTER
#  define INTHASH_SHRINK_AFTER 8
#endif

INTHASH_INLINE void
inthash_too_large(void)
{
    PERL_PANIC_ERROR_INTERNAL_MEMORY_SIZE_INTEGER_HASH_GROWTH_LIMIT();
}

INTHASH_INLINE void
inthash_memory_wrap(void)
{
    croak_memory_wrap();
}

/* A slot the table knows is present was not found. */
INTHASH_INLINE void
inthash_corrupt(void)
{
    PERL_PANIC_ERROR_INTERNAL_HASH_INTEGER_INDEX_CORRUPT();
}

/* The golden ratio, as a multiplier that spreads each bit of its operand
 * into the higher bits of the product. The 64-bit one is built from
 * halves because older perls and compilers lack UINT64_C. */
#define INTHASH_GOLDEN_32 0x9e3779b9U
#if UVSIZE == 8
#  define INTHASH_GOLDEN_UV (((UV)0x9e3779b9U << 32) | (UV)0x7f4a7c15U)
#else
#  define INTHASH_GOLDEN_UV ((UV)INTHASH_GOLDEN_32)
#endif

/* A value mixed into every table's seed. Perl 5.34 and later keep the
 * interpreter's random hash seed in words this can read. A bundled copy
 * for older perls can define this before including the file. */
#ifndef INTHASH_GLOBAL_SEED
#  ifdef PERL_HASH_SEED_WORDS
#    define INTHASH_GLOBAL_SEED ((UV)PL_hash_seed_w[0])
#  else
#    define INTHASH_GLOBAL_SEED 0
#  endif
#endif

/* Linear probing needs a hash that spreads nearby keys, since addresses
 * share their low bits and cluster. One multiply by the golden ratio
 * spreads each key bit upwards, and the home slot comes from the top
 * bits of the product. Fibonacci hashing, as this is, spreads runs and
 * strides of keys almost evenly there, where the low bits of the product
 * would cluster.
 *
 * A perl with 64-bit integers but 32-bit pointers folds the key to 32
 * bits first, since a 64-bit multiply is slow there and addresses fit in
 * 32 bits anyway. The full key is still compared on lookup, so the fold
 * costs only collisions between keys that differ above bit 31.
 *
 * The seed varies the layout between tables and between runs. It does
 * not protect a table from keys chosen to collide; a single multiply is
 * too weak for that whatever the seed. Code that takes keys from
 * untrusted input must bound them, as decoders do by input length. */
#if UVSIZE == 8 && PTRSIZE == 8
typedef UV INTHASH_HASH_t;
#  define INTHASH_HASH_BITS 64
#else
typedef U32 INTHASH_HASH_t;
#  define INTHASH_HASH_BITS 32
#endif

INTHASH_INLINE INTHASH_HASH_t
inthash_hash(const INTHASH_t *table, UV key)
{
    UV x = key ^ table->seed;
#if UVSIZE == 8 && PTRSIZE == 8
    return x * INTHASH_GOLDEN_UV;
#else
    U32 y;
#  if UVSIZE == 8
    y = (U32)x ^ (U32)(x >> 32);
#  else
    y = (U32)x;
#  endif
    return y * INTHASH_GOLDEN_32;
#endif
}

/* A table's seed mixes its address with the global seed, over the full
 * width of a UV. */
INTHASH_INLINE UV
inthash_seed_for(const INTHASH_t *table)
{
    UV x = PTR2UV(table) ^ INTHASH_GLOBAL_SEED;
    x *= INTHASH_GOLDEN_UV;
    return x ^ (x >> (UVSIZE * 4));
}

/* The index stays at most three quarters full. A module that values
 * lookup speed over memory can define INTHASH_HALF_LOAD to keep it at
 * most half full, which shortens probes for random and widely strided
 * keys. */
INTHASH_INLINE UV
inthash_limit_for(U32 bits)
{
    const UV slots = (UV)1 << bits;
#ifdef INTHASH_HALF_LOAD
    return slots / 2;
#else
    return slots - slots / 4;
#endif
}

/* The fewest index bits that hold size entries. */
INTHASH_INLINE U32
inthash_bits_for(UV size)
{
    U32 bits = INTHASH_MIN_BITS;
    while (inthash_limit_for(bits) < size) {
        if (++bits > INTHASH_MAX_BITS)
            inthash_too_large();
    }
    return bits;
}

/* A multiplicative hash mixes best into the top bits of its product, so
 * those choose the home slot. The tag needs other bits of the hash, in
 * the bits of a slot above the entry number. A 64-bit product has the
 * low half to spare, so its tag bits come straight from there under a
 * stored mask. A 32-bit hash has none, so the bits below the home slot
 * are shifted up into place. Each lookup computes both, so the table
 * stores the shift and the mask rather than derive them from bits. */
INTHASH_INLINE U32
inthash_home(const INTHASH_t *table, INTHASH_HASH_t hash)
{
    return (U32)(hash >> table->shift);
}

INTHASH_INLINE U32
inthash_tag(const INTHASH_t *table, INTHASH_HASH_t hash)
{
#if INTHASH_HASH_BITS == 64
    return (U32)hash & table->high;
#else
    return hash << table->bits;
#endif
}

INTHASH_INLINE UV
inthash_slot_entry(const INTHASH_t *table, U32 slot)
{
    return (UV)(slot & table->mask) - 1;
}

/* Returns the position of the index slot holding exactly slot, searching
 * from hash's home slot. The slot must be present. Earlier slots in the
 * probe may have been cleared, so the search cannot stop at an empty
 * one, and it is bounded so a corrupt index panics instead of looping. */
INTHASH_INLINE U32
inthash_index_locate(const INTHASH_t *table, INTHASH_HASH_t hash, U32 slot)
{
    U32 pos = inthash_home(table, hash);
    U32 left = table->mask;
    while (table->index[pos] != slot) {
        if (!left--)
            inthash_corrupt();
        pos = (pos + 1) & table->mask;
    }
    return pos;
}

INTHASH_INLINE void
inthash_index_insert(INTHASH_t *table, INTHASH_HASH_t hash, UV entry)
{
    U32 pos = inthash_home(table, hash);
    while (table->index[pos])
        pos = (pos + 1) & table->mask;
    table->index[pos] = inthash_tag(table, hash) | (U32)(entry + 1);
}

/* Replaces the index with one of 2**bits slots and refills it from the
 * entries. The new index is allocated before the table changes, so a
 * failed allocation leaves the table as it was. */
INTHASH_INLINE void
inthash_index_build(INTHASH_t *table, U32 bits)
{
    U32 *index;
    UV i;
    if (bits > INTHASH_MAX_BITS)
        inthash_too_large();
    Newxz(index, (UV)1 << bits, U32);
    Safefree(table->index);
    table->index = index;
    table->bits = bits;
    table->shift = INTHASH_HASH_BITS - bits;
    table->mask = (U32)(((UV)1 << bits) - 1);
    table->high = ~table->mask;
    table->limit = inthash_limit_for(bits);
    for (i = 0; i < table->items; ++i)
        inthash_index_insert(table, inthash_hash(table, table->entries[i].key), i);
}

/* Returns a table with room for at least size entries before it grows.
 * The constructor allocates only the table itself: the first store
 * allocates the room reserved. A failed allocation there leaves the
 * table, which the caller already owns, as it was, whereas a failure
 * here after a first allocation would leak it. */
INTHASH_INLINE INTHASH_t *
inthash_new_size(UV size)
{
    INTHASH_t *table;

    /* Refuse a size that the first store could not allocate. */
    if (size > INTHASH_SCAN_MAX)
        (void)inthash_bits_for(size);
    if (size > UV_MAX / sizeof(INTHASH_ENTRY_t))
        inthash_memory_wrap();

    Newxz(table, 1, INTHASH_t);
    table->seed = inthash_seed_for(table);
    table->limit = size;
    return table;
}

INTHASH_INLINE INTHASH_t *
inthash_new(void)
{
    return inthash_new_size(0);
}

INTHASH_INLINE UV
inthash_count(const INTHASH_t *table)
{
    return table->items;
}

/* Returns the position of key in the entries, or table->items if it is
 * absent. Only for a table without an index. The scan always runs to the
 * end and selects the match arithmetically: where a hit lies varies from
 * lookup to lookup, so a branch on it would mispredict. */
INTHASH_INLINE UV
inthash_scan(const INTHASH_t *table, UV key)
{
    UV i, found = table->items;
    for (i = 0; i < table->items; ++i)
        found ^= (found ^ i) & ((UV)0 - (UV)(table->entries[i].key == key));
    return found;
}

/* Probes for key. Returns its entry, or NULL with *posp set to the empty
 * slot where the probe ended, which is where key belongs if the index
 * does not change first. On a hit *posp is the slot holding key.
 *
 * XORing a slot with the probe's tag leaves the entry number plus one
 * when the tags match, and a value above the mask when they differ. An
 * empty slot leaves the tag itself, which could pass for an entry number
 * only if the tag were 0, and then it is 0, which no entry number plus
 * one is. So one compare both rejects other tags and decodes the entry.
 * It has to compare against the mask: testing that no tag bits remain
 * would accept an empty slot whose tag is just the bit above the mask,
 * since one less than that is the mask itself. */
INTHASH_INLINE INTHASH_ENTRY_t *
inthash_index_probe(const INTHASH_t *table, UV key, INTHASH_HASH_t hash, U32 *posp)
{
    const U32 tag = inthash_tag(table, hash);
    const U32 mask = table->mask;
    U32 pos = inthash_home(table, hash);
    for (;;) {
        const U32 slot = table->index[pos];
        const U32 e = slot ^ tag;
        if (e - 1 < mask) {
            INTHASH_ENTRY_t * const entry = &table->entries[e - 1];
            if (entry->key == key) {
                *posp = pos;
                return entry;
            }
        }
        else if (!slot) {
            *posp = pos;
            return NULL;
        }
        pos = (pos + 1) & mask;
    }
}

/* Returns the entry for key, or NULL. */
INTHASH_INLINE INTHASH_ENTRY_t *
inthash_find(INTHASH_t *table, UV key)
{
    U32 pos;
    if (!table->index) {
        const UV i = inthash_scan(table, key);
        return i < table->items ? &table->entries[i] : NULL;
    }
    return inthash_index_probe(table, key, inthash_hash(table, key), &pos);
}

/* Returns the value for key, or NULL. Use inthash_find to tell a NULL
 * value from a missing key. */
INTHASH_INLINE void *
inthash_fetch(INTHASH_t *table, UV key)
{
    INTHASH_ENTRY_t * const entry = inthash_find(table, key);
    return entry ? entry->value : NULL;
}

/* inthash_lvalue below, for a table without an index or one that must
 * grow. It probes again rather than take the probe's result, which keeps
 * the common path free of everything here. */
INTHASH_NOINLINE static INTHASH_ENTRY_t *
inthash_lvalue_slow(INTHASH_t *table, UV key, bool *is_new)
{
    INTHASH_HASH_t hash = 0;
    U32 pos = 0;
    INTHASH_ENTRY_t *entry;

    if (table->index) {
        hash = inthash_hash(table, key);
        entry = inthash_index_probe(table, key, hash, &pos);
        if (entry) {
            if (is_new)
                *is_new = FALSE;
            return entry;
        }
    }
    else {
        const UV i = inthash_scan(table, key);
        if (i < table->items) {
            if (is_new)
                *is_new = FALSE;
            return &table->entries[i];
        }
    }

    /* A new key. Make room before changing anything, so a failed
     * allocation leaves the table as it was. The entries grow by half
     * again. A small table gains an index when it outgrows scanning, and
     * an index doubles when the new key would pass its load limit. */
    if (table->items == table->allocated) {
        INTHASH_ENTRY_t *entries = table->entries;
        UV size;
        if (!table->allocated) {
            /* The first store, which allocates any room reserved. */
            size = table->limit > 4 ? table->limit : 4;
        }
        else {
            UV more = table->allocated / 2;
            if (more < 4)
                more = 4;
            if (table->allocated > UV_MAX / sizeof(INTHASH_ENTRY_t) - more)
                inthash_memory_wrap();
            size = table->allocated + more;
        }
        Renew(entries, size, INTHASH_ENTRY_t);
        table->entries = entries;
        table->allocated = size;
    }
    if (table->index) {
        /* The probe found the slot for the new key, unless the index has
         * to be rebuilt first. */
        if (table->items >= table->limit) {
            inthash_index_build(table, table->bits + 1);
            inthash_index_insert(table, hash, table->items);
        }
        else
            table->index[pos] = inthash_tag(table, hash) | (U32)(table->items + 1);
    }
    else if (table->items >= INTHASH_SCAN_MAX || table->limit > INTHASH_SCAN_MAX) {
        /* The table has outgrown scanning, or reserved more than a scan
         * holds. Index the existing entries, then the new one. */
        const UV want = table->items + 1 > table->limit
                      ? table->items + 1 : table->limit;
        inthash_index_build(table, inthash_bits_for(want));
        inthash_index_insert(table, inthash_hash(table, key), table->items);
    }
    entry = &table->entries[table->items];
    entry->key = key;
    entry->value = NULL;
    table->items++;
    table->generation++;
    if (is_new)
        *is_new = TRUE;
    return entry;
}

/* Returns the entry for key, adding the key with a NULL value if it is
 * new. Sets *is_new to say which, when is_new is not NULL. One probe
 * serves both the lookup and the insertion. A key that is present, or new
 * and fits without growing anything, is handled here; the rest goes out
 * of line, so callers do not carry the growth code. */
INTHASH_INLINE INTHASH_ENTRY_t *
inthash_lvalue(INTHASH_t *table, UV key, bool *is_new)
{
    if (table->index) {
        U32 pos;
        const INTHASH_HASH_t hash = inthash_hash(table, key);
        INTHASH_ENTRY_t *entry = inthash_index_probe(table, key, hash, &pos);

        if (entry) {
            if (is_new)
                *is_new = FALSE;
            return entry;
        }
        if (table->items < table->allocated && table->items < table->limit) {
            table->index[pos] = inthash_tag(table, hash) | (U32)(table->items + 1);
            entry = &table->entries[table->items];
            entry->key = key;
            entry->value = NULL;
            table->items++;
            table->generation++;
            if (is_new)
                *is_new = TRUE;
            return entry;
        }
    }
    return inthash_lvalue_slow(table, key, is_new);
}

/* Sets the value for key, adding the key if it is new, and returns its
 * entry. */
INTHASH_INLINE INTHASH_ENTRY_t *
inthash_store(INTHASH_t *table, UV key, void *value)
{
    INTHASH_ENTRY_t * const entry = inthash_lvalue(table, key, NULL);
    entry->value = value;
    return entry;
}

/* Empties index slot hole and closes the gap. Each later slot in the
 * probe run moves back into the hole unless its home slot lies after the
 * hole, where moving it would put it before the start of its own probe. */
INTHASH_INLINE void
inthash_index_remove(INTHASH_t *table, U32 hole)
{
    const U32 mask = table->mask;
    U32 pos = hole;
    for (;;) {
        U32 slot, home;
        pos = (pos + 1) & mask;
        slot = table->index[pos];
        if (!slot)
            break;
        home = inthash_home(table, inthash_hash(table,
                   table->entries[inthash_slot_entry(table, slot)].key));
        if (((pos - home) & mask) >= ((pos - hole) & mask)) {
            table->index[hole] = slot;
            hole = pos;
        }
    }
    table->index[hole] = 0;
}

/* Removes key. Returns whether it was present, and stores its value in
 * *valuep when valuep is not NULL. */
INTHASH_INLINE bool
inthash_delete(INTHASH_t *table, UV key, void **valuep)
{
    UV entry, last;
    if (table->index) {
        U32 pos;
        const INTHASH_ENTRY_t * const found
            = inthash_index_probe(table, key, inthash_hash(table, key), &pos);
        if (!found)
            return FALSE;
        entry = (UV)(found - table->entries);
        inthash_index_remove(table, pos);
    }
    else {
        entry = inthash_scan(table, key);
        if (entry == table->items)
            return FALSE;
    }
    if (valuep)
        *valuep = table->entries[entry].value;

    /* Keep the entries dense: move the last one into the gap. Its index
     * slot holds its tag and entry number, so find it by that value
     * rather than by comparing keys. */
    last = table->items - 1;
    if (entry != last) {
        if (table->index) {
            const INTHASH_HASH_t hash = inthash_hash(table, table->entries[last].key);
            const U32 tag = inthash_tag(table, hash);
            const U32 pos = inthash_index_locate(table, hash, tag | (U32)(last + 1));
            table->index[pos] = tag | (U32)(entry + 1);
        }
        table->entries[entry] = table->entries[last];
    }
    table->items--;
    table->generation++;
    return TRUE;
}

/* Empties a table that has entries or a large index, for inthash_clear
 * below. */
INTHASH_INLINE void
inthash_clear_used(INTHASH_t *table)
{
    /* Two, so a walk cannot mistake a clear for deleting its current
     * entry. An empty table has nothing a walk could notice. */
    if (table->items)
        table->generation += 2;
    if (table->index) {
        const UV slots = (UV)table->mask + 1;
        const bool small = slots > INTHASH_KEEP_SLOTS && table->items <= slots / 16;
        table->small_clears = small ? table->small_clears + 1 : 0;
        if (small && table->small_clears >= INTHASH_SHRINK_AFTER) {
            table->small_clears = 0;
            Safefree(table->index);
            Safefree(table->entries);
            table->index = NULL;
            table->entries = NULL;
            table->allocated = 0;
            table->bits = table->mask = table->high = table->shift = 0;
            table->limit = 0;
        }
        else if (table->items < slots / 32) {
            /* Each entry's slot holds its tag and number. */
            UV i;
            for (i = 0; i < table->items; ++i) {
                const INTHASH_HASH_t hash = inthash_hash(table, table->entries[i].key);
                table->index[inthash_index_locate(table, hash,
                    inthash_tag(table, hash) | (U32)(i + 1))] = 0;
            }
        }
        else
            Zero(table->index, slots, U32);
    }
    table->items = 0;
}

/* Removes every entry. A table that has grown past INTHASH_KEEP_SLOTS
 * frees its arrays and starts small again after INTHASH_SHRINK_AFTER
 * clears in a row that each found at most a sixteenth of its index in
 * use; this only frees memory. Otherwise the arrays are kept, and only
 * the index slots in use are cleared when few are.
 *
 * An empty clear of a large table counts towards freeing it too, so a
 * table that once held many keys and afterwards is only cleared empty
 * does not keep its arrays for good.
 *
 * Callers often clear tables they never used, so the test for that sits
 * here, small enough to inline, while compilers tend to call the rest
 * out of line. Without an index the mask is 0, so an unused table costs
 * two compares. Clearing an empty table changes nothing a walk could
 * notice, so it does not count as a change. */
INTHASH_INLINE void
inthash_clear(INTHASH_t *table)
{
    if (table->items || table->mask >= INTHASH_KEEP_SLOTS)
        inthash_clear_used(table);
}

INTHASH_INLINE void
inthash_free(INTHASH_t *table)
{
    if (!table)
        return;
    Safefree(table->index);
    Safefree(table->entries);
    Safefree(table);
}

/* Iteration walks the entries in order. Deleting the entry returned last
 * moves the final entry, which the walk has not reached, into its place,
 * so the walk looks at that position again. */
INTHASH_INLINE void
inthash_iter_init(INTHASH_t *table, INTHASH_ITER_t *iter)
{
    iter->table = table;
    iter->next = 0;
    iter->last_key = 0;
    iter->generation = table->generation;
    iter->have_last = FALSE;
}

/* Returns the next entry, or NULL when the walk is complete. */
INTHASH_INLINE INTHASH_ENTRY_t *
inthash_iter_next(INTHASH_ITER_t *iter)
{
    INTHASH_t * const table = iter->table;
#ifdef INTHASH_CHECK_ITERATION
    if (table->generation != iter->generation) {
        const bool deleted_last
            = iter->have_last && !inthash_find(table, iter->last_key);
        if (table->generation != iter->generation + 1 || !deleted_last)
            PERL_PANIC_ERROR_INTERNAL_ITERATOR_INTEGER_HASH_MODIFIED();
        iter->generation = table->generation;
    }
#endif
    if (iter->have_last && iter->next < table->items
        && table->entries[iter->next].key == iter->last_key)
        iter->next++;
    if (iter->next >= table->items) {
        iter->have_last = FALSE;
        return NULL;
    }
    iter->have_last = TRUE;
    iter->last_key = table->entries[iter->next].key;
    return &table->entries[iter->next];
}

#endif /* PERL_INTHASH_H_ */
