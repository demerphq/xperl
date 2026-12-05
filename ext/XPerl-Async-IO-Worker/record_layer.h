static bool
S_record_would_block(int error)
{
#ifdef EWOULDBLOCK
    return error == EAGAIN || error == EWOULDBLOCK;
#else
    return error == EAGAIN;
#endif
}

/* Record prefixes belong to the stream so an interrupted task can hand
 * them to ordinary PerlIO reads. Scanning does not advance the read offset.
 */
typedef struct {
    U32 references;
    SV *buffer;
    SV *separator;
    Size_t *failure;
    STRLEN offset, scan, matched, start, end;
    UV fixed, characters;
    int mode;
    bool collecting, ready, progress, eof, empty_record, called;
    bool file, positionable, simple_position, has_origin, origin_invalid, consume, borrowed;
    /* Set when input arrived by a path whose external length is unknown. */
    bool untracked;
    /* A layer below the one we take from translates newlines, so only that
     * layer can map a partial prefix back to an external position. */
    bool translated_below;
    Off_t origin;
    /* Positions below are measured from the start of the prefix, so they
     * survive consumed input being chopped from the buffer: mark_base is the
     * amount chopped. Marks are the positions of newlines that a CRLF layer
     * translated from two external bytes. When :crlf is the layer we take
     * from, each take ends with at most one, so marks are recorded as input
     * arrives. When translation happens further down, chunks record exact
     * cookies at each refill of the layer we take from. */
    SV *marks;
    SV *chunks;
    STRLEN mark_base;
    /* The chunk still being taken from the lower layer's current buffer. */
    STRLEN open_start;
    Off_t open_cookie;
    /* Where input from the lower layer's current buffer begins. A remainder
     * at or after it can be handed back. */
    STRLEN tail_start;
} worker_record_state;

typedef struct {
    STRLEN start, end;
    Off_t cookie;
    bool ambiguous;
} worker_record_chunk;

typedef struct {
    PerlIOl base;
    worker_record_state *state;
} worker_record_layer;

static const PerlIO_funcs *worker_record_table(void);

static void
worker_record_release(pTHX_ void *pointer)
{
    worker_record_state *state = (worker_record_state *)pointer;
    if (!--state->references) {
        SvREFCNT_dec(state->buffer);
        SvREFCNT_dec(state->separator);
        SvREFCNT_dec(state->marks);
        SvREFCNT_dec(state->chunks);
        Safefree(state->failure);
        Safefree(state);
    }
}

static void
worker_record_done(pTHX_ void *pointer)
{
    worker_record_state *state = (worker_record_state *)pointer;
    state->collecting = FALSE;
    worker_record_release(aTHX_ pointer);
}

static void
worker_record_reset(worker_record_state *state)
{
    state->scan = state->start = state->offset;
    state->matched = state->characters = 0;
    state->ready = state->empty_record = FALSE;
}

static void
worker_record_consumed(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    if (state->offset == SvCUR(state->buffer)) {
        SV *empty = newSVpvs("");
        SvREFCNT_dec(state->buffer);
        state->buffer = empty;
        state->offset = 0;
        state->has_origin = state->origin_invalid = FALSE;
        state->untracked = FALSE;
        state->mark_base = state->tail_start = state->open_start = 0;
        if (state->marks)
            SvCUR_set(state->marks, 0);
        if (state->chunks)
            SvCUR_set(state->chunks, 0);
        PerlIOBase(f)->flags &= ~PERLIO_F_RDBUF;
        if (state->eof)
            PerlIOBase(f)->flags |= PERLIO_F_EOF;
    }
    worker_record_reset(state);
}

static IV
worker_record_pushed(pTHX_ PerlIO *f, const char *mode, SV *arg, PerlIO_funcs *tab)
{
    worker_record_layer *layer = PerlIOSelf(f, worker_record_layer);
    worker_record_state *state;
    IV result = PerlIOBase_pushed(aTHX_ f, mode, arg, tab);
    if (result)
        return result;
    Newxz(state, 1, worker_record_state);
    state->references = 1;
    state->buffer = newSVpvs("");
    state->mode = -1;
    state->simple_position = TRUE;
    layer->state = state;
    layer->base.flags |= PerlIOBase(PerlIONext(f))->flags & PERLIO_F_UTF8;
    for (PerlIO *next = PerlIONext(f); PerlIOValid(next); next = PerlIONext(next)) {
        if (PerlIOBase(next)->flags & (PERLIO_F_UTF8 | PERLIO_F_CRLF))
            state->simple_position = FALSE;
#ifdef XPERL_WORKER_SUPPORTED
        if (PerlIOBase(next)->tab == worker_file_table())
            state->file = TRUE;
#endif
    }
    return 0;
}

static void
worker_record_mark(worker_record_state *state, STRLEN position)
{
    STRLEN mark = state->mark_base + position;
    if (!state->marks)
        state->marks = newSVpvs("");
    sv_catpvn(state->marks, (const char *)&mark, sizeof(mark));
}

/* Count the translated newlines at positions from..to-1. */
static Off_t
worker_record_marks_between(const worker_record_state *state, STRLEN from, STRLEN to)
{
    const STRLEN *marks;
    STRLEN total, low, high, below_from;
    if (!state->marks || from >= to)
        return 0;
    marks = (const STRLEN *)SvPVX(state->marks);
    total = SvCUR(state->marks) / sizeof(STRLEN);
    for (low = 0, high = total; low < high; ) {
        STRLEN middle = low + (high - low) / 2;
        if (marks[middle] < from) low = middle + 1; else high = middle;
    }
    below_from = low;
    for (high = total; low < high; ) {
        STRLEN middle = low + (high - low) / 2;
        if (marks[middle] < to) low = middle + 1; else high = middle;
    }
    return (Off_t)(low - below_from);
}

/* Mixed line endings within a chunk. The lower layer's tell has just put
 * back any undecoded bytes, so if the buffer of the layer beneath it still
 * holds the chunk's external bytes, they end at its pointer. Translating
 * them must reproduce the chunk exactly; that also shows which newlines
 * came from CRLF pairs. */
static bool
worker_record_match_raw(pTHX_ PerlIO *f, const worker_record_chunk *chunk, Off_t cookie)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    PerlIO *lower = PerlIONext(PerlIONext(f));
    const char *decoded = SvPVX(state->buffer);
    const STDCHAR *raw, *base;
    STRLEN length = (STRLEN)(cookie - chunk->cookie), in = 0;
    STRLEN out = chunk->start, marks = state->marks ? SvCUR(state->marks) : 0;
    if (!PerlIOValid(lower) || !PerlIO_fast_gets(lower))
        return FALSE;
    base = PerlIO_get_base(lower);
    raw = PerlIO_get_ptr(lower);
    if (!base || raw < base || (STRLEN)(raw - base) < length)
        return FALSE;
    raw -= length;
    while (in < length && out < chunk->end) {
        if (raw[in] == '\r' && in + 1 < length && raw[in + 1] == '\n'
            && decoded[out - state->mark_base] == '\n') {
            worker_record_mark(state, out - state->mark_base);
            in += 2;
        }
        else if (raw[in] == decoded[out - state->mark_base])
            ++in;
        else
            break;
        ++out;
    }
    if (in == length && out == chunk->end)
        return TRUE;
    if (state->marks)
        SvCUR_set(state->marks, marks);
    return FALSE;
}

/* Before the lower layer refills, ask it where its now-empty buffer ends.
 * That closes a chunk with exact cookies at both ends. Inside the chunk a
 * newline maps to one external byte or two: if the cookies show that all
 * newlines or none were translated, every position is exact, otherwise
 * only the chunk's ends are. */
static void
worker_record_checkpoint(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    worker_record_chunk chunk;
    const char *bytes;
    STRLEN index, newlines = 0;
    Off_t cookie;
    if (!state->translated_below || !state->has_origin || state->origin_invalid
        || state->untracked || state->open_start < state->mark_base)
        return;
    chunk.start = state->open_start;
    chunk.end = state->mark_base + SvCUR(state->buffer);
    if (chunk.end == chunk.start)
        return;
    cookie = PerlIO_tell(PerlIONext(f));
    if (cookie < 0) {
        state->untracked = TRUE;
        return;
    }
    chunk.cookie = state->open_cookie;
    bytes = SvPVX(state->buffer);
    for (index = chunk.start; index < chunk.end; ++index)
        newlines += bytes[index - state->mark_base] == '\n';
    chunk.ambiguous = FALSE;
    if (cookie - chunk.cookie == (Off_t)(chunk.end - chunk.start + newlines)) {
        for (index = chunk.start; index < chunk.end; ++index)
            if (bytes[index - state->mark_base] == '\n')
                worker_record_mark(state, index - state->mark_base);
    }
    else if (cookie - chunk.cookie != (Off_t)(chunk.end - chunk.start)
             && !worker_record_match_raw(aTHX_ f, &chunk, cookie))
        chunk.ambiguous = TRUE;
    if (!state->chunks)
        state->chunks = newSVpvs("");
    sv_catpvn(state->chunks, (const char *)&chunk, sizeof(chunk));
    state->open_start = chunk.end;
    state->open_cookie = cookie;
}

/* The external cookie of a buffer position, measured like the marks. */
static bool
worker_record_position(const worker_record_state *state, STRLEN position, Off_t *cookie)
{
    const worker_record_chunk *chunks;
    STRLEN index, total;
    if (!state->has_origin || state->origin_invalid || state->untracked)
        return FALSE;
    if (position >= state->open_start) {
        /* Translation below hides how the open chunk maps until it closes. */
        if (state->translated_below && position != state->open_start)
            return FALSE;
        *cookie = state->open_cookie + (Off_t)(position - state->open_start)
            + worker_record_marks_between(state, state->open_start, position);
        return TRUE;
    }
    if (!state->chunks)
        return FALSE;
    chunks = (const worker_record_chunk *)SvPVX(state->chunks);
    total = SvCUR(state->chunks) / sizeof(worker_record_chunk);
    for (index = 0; index < total; ++index) {
        const worker_record_chunk *chunk = chunks + index;
        if (position < chunk->start || position >= chunk->end)
            continue;
        if (chunk->ambiguous && position != chunk->start)
            return FALSE;
        *cookie = chunk->cookie + (Off_t)(position - chunk->start)
            + worker_record_marks_between(state, chunk->start, position);
        return TRUE;
    }
    return FALSE;
}

/* Return an unconsumed remainder to the lower layer's buffer, which still
 * holds those bytes after our takes, so its own position logic applies. */
static bool
worker_record_untake(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    PerlIO *next = PerlIONext(f);
    const STRLEN rest = SvCUR(state->buffer) - state->offset;
    STDCHAR *base, *pointer;
    if (state->untracked || state->mark_base + state->offset < state->tail_start
        || !PerlIOValid(next) || !PerlIO_fast_gets(next))
        return FALSE;
    base = PerlIO_get_base(next);
    pointer = PerlIO_get_ptr(next);
    if (!base || pointer < base || (STRLEN)(pointer - base) < rest
        || memNE(pointer - rest, SvPVX(state->buffer) + state->offset, rest))
        return FALSE;
    PerlIO_set_ptrcnt(next, pointer - rest, PerlIO_get_cnt(next) + rest);
    state->offset = SvCUR(state->buffer);
    worker_record_consumed(aTHX_ f);
    return TRUE;
}

/* Recompute the cookie after consuming up to offset. */
static void
worker_record_advance_origin(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    const STRLEN position = state->mark_base + state->offset;
    Off_t cookie;
    if (!state->has_origin || state->origin_invalid
        || state->offset >= SvCUR(state->buffer))
        return;
    if (worker_record_position(state, position, &cookie))
        state->origin = cookie;
    else if (!(state->translated_below && position > state->open_start
               && worker_record_untake(aTHX_ f)))
        state->origin_invalid = TRUE;
}

static IV
worker_record_popped(pTHX_ PerlIO *f)
{
    worker_record_layer *layer = PerlIOSelf(f, worker_record_layer);
    if (layer->state) {
        worker_record_release(aTHX_ layer->state);
        layer->state = NULL;
    }
    return 0;
}

static U32
worker_record_query(pTHX_ PerlIO *f)
{
    worker_record_layer *layer = PerlIOSelf(f, worker_record_layer);
    U32 flags = layer->base.flags;
    U32 result = flags & PERLIO_F_CANREAD ? PERLIO_NBIO_READ : 0;
    PERL_UNUSED_CONTEXT;
    if (!layer->state || flags & (PERLIO_F_TTY | PERLIO_F_LINEBUF))
        return 0;
    if ((flags & PERLIO_F_CANWRITE)
        && layer->state->offset == SvCUR(layer->state->buffer))
        result |= PERLIO_NBIO_WRITE | PERLIO_NBIO_FINISH;
    return result | PERLIO_NBIO_POSITION;
}

static void
worker_record_scan(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    const U8 *bytes = (const U8 *)SvPVX(state->buffer);
    const STRLEN length = SvCUR(state->buffer);
    if (state->ready)
        return;
    if (state->mode == 0) {
        const U8 *separator = (const U8 *)SvPVX(state->separator);
        const STRLEN size = SvCUR(state->separator);
        while (state->scan < length) {
            U8 next = bytes[state->scan++];
            while (state->matched && separator[state->matched] != next)
                state->matched = state->failure[state->matched - 1];
            if (separator[state->matched] == next)
                ++state->matched;
            if (state->matched == size) {
                state->ready = TRUE;
                state->end = state->scan;
                return;
            }
        }
    }
    else if (state->mode == 1) {
        while (state->scan < length) {
            U8 next = bytes[state->scan++];
            if (state->start == state->scan - 1 && next == '\n') {
                ++state->start;
                continue;
            }
            state->matched = next == '\n' ? state->matched + 1 : 0;
            if (state->matched == 2) {
                state->ready = TRUE;
                state->end = state->scan;
                return;
            }
        }
    }
    else if (state->mode == 2) {
        while (state->scan < length) {
            STRLEN size = PerlIO_isutf8(f) ? UTF8SKIP(bytes + state->scan) : 1;
            if (size > length - state->scan)
                break;
            state->scan += size;
            if (++state->characters == state->fixed) {
                state->ready = TRUE;
                state->end = state->scan;
                return;
            }
        }
    }
    if (state->eof) {
        state->end = length;
        state->ready = state->start < length || state->empty_record;
    }
}

static SSize_t
worker_record_read(pTHX_ PerlIO *f, void *target, Size_t count)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    STRLEN available = SvCUR(state->buffer) - state->offset;
    if (!count)
        return 0;
    if (!state->collecting) {
        if (available) {
            Size_t take = count < available ? count : available;
            Copy(SvPVX(state->buffer) + state->offset, target, take, char);
            state->offset += take;
            worker_record_advance_origin(aTHX_ f);
            worker_record_consumed(aTHX_ f);
            return take;
        }
        /* Revalidate before inspecting state after calling down: a codec
         * callback can close it. Only native attempts supply the enclosing
         * lifetime guard for layer structures.
         */
        bool guarded = PerlIONbioActive(f) != 0;
        SSize_t got = PerlIO_read(PerlIONext(f), target, count);
        if (!guarded)
            return !got && S_record_would_block(errno) ? -1 : got;
        if (PerlIOValid(f) && PerlIOBase(f)->tab == worker_record_table()
            && PerlIOSelf(f, worker_record_layer)->state == state) {
            PerlIO *next = PerlIONext(f);
            if (!got && PerlIO_error(next))
                return -1;
            if (PerlIO_eof(next)) {
                state->eof = TRUE;
                PerlIOBase(f)->flags |= PERLIO_F_EOF;
            }
            else if (!got && S_record_would_block(errno)) {
                /* Buffered Read callbacks can return zero on EAGAIN.
                 * Our unbuffered callback must report a wait as -1, so a
                 * buffer installed above us does not mistake it for EOF.
                 */
                return -1;
            }
        }
        return got;
    }
    state->called = TRUE;
    if (PerlIO_eof(PerlIONext(f)))
        state->eof = TRUE;
    worker_record_scan(aTHX_ f);
    if (!state->ready && !state->eof) {
        PerlIO *next = PerlIONext(f);
        if (state->file && state->positionable && !state->has_origin
            && !SvCUR(state->buffer)) {
            state->origin = PerlIO_tell(next);
            if (state->origin < 0)
                return -1;
            state->has_origin = TRUE;
            state->open_start = state->mark_base + SvCUR(state->buffer);
            state->open_cookie = state->origin;
        }
        if (PerlIO_fast_gets(next)) {
            /* Leave a record's suffix in the decoder's own buffer so its
             * position calculations still apply. A peek borrows that buffer
             * without advancing it.
             */
            SSize_t available = PerlIO_get_cnt(next);
            if (available <= 0) {
                worker_record_checkpoint(aTHX_ f);
                (void)PerlIO_fill(next);
                state->tail_start = state->mark_base + SvCUR(state->buffer);
                if (!PerlIOValid(f) || PerlIOBase(f)->tab != worker_record_table()
                    || !(PerlIOBase(f)->flags & PERLIO_F_CANREAD)) {
                    SETERRNO(EBADF, 0);
                    return -1;
                }
                next = PerlIONext(f);
                available = PerlIO_get_cnt(next);
            }
            if (available > 0) {
                STRLEN previous = SvCUR(state->buffer);
                Size_t take = (Size_t)available > PERLIO_NBIO_MAX
                    ? PERLIO_NBIO_MAX : (Size_t)available;
                STDCHAR *pointer = PerlIO_get_ptr(next);
                if (!state->consume && !previous && take > UTF8_MAXBYTES)
                    take = UTF8_MAXBYTES;
                sv_catpvn(state->buffer, pointer, take);
                worker_record_scan(aTHX_ f);
                if (state->ready && state->end >= previous) {
                    take = state->end - previous;
                    SvCUR_set(state->buffer, state->end);
                    *SvEND(state->buffer) = 0;
                }
                state->borrowed = !state->consume && !previous && state->ready;
                if (!state->borrowed) {
                    STDCHAR *after;
                    PerlIO_set_ptrcnt(next, pointer + take, available - take);
                    /* A CRLF layer steps over the LF of a translated pair,
                     * so its pointer moves one byte further than we took. */
                    after = PerlIO_get_ptr(next);
                    if (after == pointer + take + 1 && take
                        && SvPVX(state->buffer)[previous + take - 1] == '\n')
                        worker_record_mark(state, previous + take - 1);
                    else if (after != pointer + take)
                        state->untracked = TRUE;
                }
                state->progress = TRUE;
                PerlIOBase(f)->flags |= PERLIO_F_RDBUF;
            }
            if (PerlIO_eof(next))
                state->eof = TRUE;
            worker_record_scan(aTHX_ f);
            return 0;
        }
        SV *scratch = sv_2mortal(newSV(PERLIO_NBIO_MAX));
        SSize_t got = PerlIO_read(PerlIONext(f), SvPVX(scratch),
            state->file ? 1 : PERLIO_NBIO_MAX);
        if (!PerlIOValid(f) || PerlIOBase(f)->tab != worker_record_table()
            || !(PerlIOBase(f)->flags & PERLIO_F_CANREAD)) {
            SETERRNO(EBADF, 0);
            return -1;
        }
        if (got > 0) {
            sv_catpvn(state->buffer, SvPVX(scratch), got);
            if (!state->simple_position)
                state->untracked = TRUE;
            state->progress = TRUE;
            PerlIOBase(f)->flags |= PERLIO_F_RDBUF;
        }
        if (PerlIO_eof(PerlIONext(f))) {
            state->eof = TRUE;
        }
        worker_record_scan(aTHX_ f);
    }
    return 0;
}

static SSize_t
worker_record_unread(pTHX_ PerlIO *f, const void *bytes, Size_t count)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    sv_insert(state->buffer, 0, state->offset, (const char *)bytes, count);
    state->offset = 0;
    state->origin_invalid = TRUE;
    state->tail_start = state->mark_base + SvCUR(state->buffer);
    worker_record_reset(state);
    PerlIOBase(f)->flags |= PERLIO_F_RDBUF;
    PerlIOBase(f)->flags &= ~PERLIO_F_EOF;
    return count;
}

static IV
worker_record_seek(pTHX_ PerlIO *f, Off_t offset, int whence)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    if (whence == SEEK_CUR && state->offset < SvCUR(state->buffer)) {
        if (!state->has_origin || state->origin_invalid) {
            SETERRNO(ENOTSUP, 0);
            return -1;
        }
        /* The prefix is discarded, so seek from its exact cookie. */
        offset += state->origin;
        whence = SEEK_SET;
    }
    IV result = PerlIO_seek(PerlIONext(f), offset, whence);
    if (result == 0 && PerlIOValid(f) && PerlIOBase(f)->tab == worker_record_table()
        && PerlIOSelf(f, worker_record_layer)->state == state) {
        state->offset = SvCUR(state->buffer);
        state->eof = FALSE;
        PerlIOBase(f)->flags &= ~PERLIO_F_EOF;
        worker_record_consumed(aTHX_ f);
    }
    return result;
}

static Off_t
worker_record_tell(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    if (state->offset < SvCUR(state->buffer)) {
        if (!state->has_origin || state->origin_invalid) {
            SETERRNO(ENOTSUP, 0);
            return -1;
        }
        return state->origin;
    }
    return PerlIO_tell(PerlIONext(f));
}

static IV
worker_record_flush(pTHX_ PerlIO *f)
{
    return PerlIOBase(f)->flags & PERLIO_F_CANWRITE
        ? PerlIO_flush(PerlIONext(f)) : 0;
}

static IV
worker_record_eof(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    if (state->offset < SvCUR(state->buffer))
        return 0;
    return PerlIO_eof(PerlIONext(f));
}

static void
worker_record_clearerr(pTHX_ PerlIO *f)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    state->eof = state->empty_record = FALSE;
    PerlIOBase_clearerr(aTHX_ f);
    PerlIO_clearerr(PerlIONext(f));
}

static SSize_t
worker_record_write(pTHX_ PerlIO *f, const void *bytes, Size_t count)
{
    worker_record_state *state = PerlIOSelf(f, worker_record_layer)->state;
    if (state->offset < SvCUR(state->buffer)) {
        SETERRNO(EBUSY, 0);
        return -1;
    }
    return PerlIO_write(PerlIONext(f), bytes, count);
}

static PerlIO *
worker_record_dup(pTHX_ PerlIO *f, PerlIO *original, CLONE_PARAMS *parameters, int flags)
{
    worker_record_state *source = PerlIOSelf(original, worker_record_layer)->state;
#ifdef XPERL_WORKER_SUPPORTED
    /* A duplicate of an async file is an ordinary handle, so it gets the
     * layers below this one and none of its record state. Input read ahead
     * by this layer or a buffer below it is past the file's position, and
     * flushing an input handle does not give it back, so a readable copy
     * seeks to the logical position that tell reports. */
    if (source->file) {
        PerlIO *next = PerlIONext(original);
        const PerlIO_funcs *table = PerlIOBase(next)->tab;
        const bool reading = PerlIOBase(original)->flags & PERLIO_F_CANREAD;
        Off_t position = 0;
        if (parameters) {
            SETERRNO(ENOTSUP, 0);
            return NULL;
        }
        if (reading && (position = worker_record_tell(aTHX_ original)) < 0)
            return NULL;
        f = table && table->Dup ? (*table->Dup)(aTHX_ f, next, parameters, flags)
            : PerlIOBase_dup(aTHX_ f, next, parameters, flags);
        if (f && reading && PerlIO_seek(f, position, SEEK_SET) < 0) {
            const int error = errno;
            PerlIO_close(f);
            SETERRNO(error, 0);
            return NULL;
        }
        return f;
    }
#endif
    f = PerlIOBase_dup(aTHX_ f, original, parameters, flags);
    if (f) {
        worker_record_state *copy = PerlIOSelf(f, worker_record_layer)->state;
        sv_setpvn(copy->buffer, SvPVX(source->buffer) + source->offset,
            SvCUR(source->buffer) - source->offset);
        copy->eof = source->eof;
        if (SvCUR(copy->buffer))
            PerlIOBase(f)->flags |= PERLIO_F_RDBUF;
    }
    return f;
}

static const PerlIO_funcs worker_record_funcs = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "async_record",
    .size = sizeof(worker_record_layer),
    .kind = PERLIO_K_RAW,
    .Pushed = worker_record_pushed,
    .Popped = worker_record_popped,
    .Binmode = PerlIOBase_binmode,
    .Fileno = PerlIOBase_fileno,
    .Dup = worker_record_dup,
    .Read = worker_record_read,
    .Unread = worker_record_unread,
    .Write = worker_record_write,
    .Seek = worker_record_seek,
    .Tell = worker_record_tell,
    .Close = PerlIOBase_close,
    .Flush = worker_record_flush,
    .Eof = worker_record_eof,
    .Error = PerlIOBase_error,
    .Clearerr = worker_record_clearerr,
    .Setlinebuf = PerlIOBase_setlinebuf,
};

static const PerlIO_funcs *
worker_record_table(void)
{
    return &worker_record_funcs;
}

static SV *
worker_record_step(pTHX_ PerlIO *stream, int mode, SV *separator, UV fixed,
                   bool consume, bool allow_empty)
{
    worker_record_state *state;
    PerlIO_nbio_result result;
    int status;
    bool stream_error = FALSE;
    char probe;
    SV *data = NULL;
    STRLEN size;
    const char *bytes = SvPVbyte(separator, size);
    if (mode < 0 || mode > 3 || (mode == 0 && !size) || (mode == 2 && !fixed)) {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EINVAL;
        return worker_perlio_result(aTHX_ PERLIO_NBIO_ERROR, &result, NULL);
    }
    if (!PerlIOValid(stream)) {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EBADF;
        return worker_perlio_result(aTHX_ PERLIO_NBIO_ERROR, &result, NULL);
    }
    if (PerlIOBase(stream)->tab != worker_record_table()) {
        if (!(PerlIO_nbio_capabilities(stream) & PERLIO_NBIO_READ)) {
            Zero(&result, 1, PerlIO_nbio_result);
            result.fd = -1;
            result.error = errno;
            return worker_perlio_result(aTHX_ PERLIO_NBIO_UNSUPPORTED, &result, NULL);
        }
        if (!PerlIO_push(aTHX_ stream, (PerlIO_funcs *)worker_record_table(), NULL, NULL))
            return NULL;
    }
    state = PerlIOSelf(stream, worker_record_layer)->state;
    state->positionable = (PerlIO_nbio_capabilities(stream) & PERLIO_NBIO_POSITION) != 0;
    state->translated_below = FALSE;
    for (PerlIO *layer = PerlIONext(PerlIONext(stream)); PerlIOValid(layer);
         layer = PerlIONext(layer)) {
        if (PerlIOBase(layer)->flags & PERLIO_F_CRLF)
            state->translated_below = TRUE;
    }
    if (state->offset) {
        sv_chop(state->buffer, SvPVX(state->buffer) + state->offset);
        state->mark_base += state->offset;
        state->scan -= state->offset;
        state->start -= state->offset;
        state->offset = 0;
    }
    if (state->mode != mode || state->fixed != fixed
        || !state->separator || SvCUR(state->separator) != size
        || !memEQ(SvPVX(state->separator), bytes, size)) {
        Size_t index, matched = 0;
        state->mode = mode;
        state->fixed = fixed;
        sv_setpvn_mg(state->separator ? state->separator : (state->separator = newSV(0)), bytes, size);
        Safefree(state->failure);
        state->failure = NULL;
        if (mode == 0 && size) {
            Newxz(state->failure, size, Size_t);
            for (index = 1; index < size; ++index) {
                while (matched && bytes[index] != bytes[matched])
                    matched = state->failure[matched - 1];
                if (bytes[index] == bytes[matched])
                    ++matched;
                state->failure[index] = matched;
            }
        }
        worker_record_reset(state);
    }
    ENTER;
    ++state->references;
    SAVEDESTRUCTOR_X(worker_record_done, state);
    state->collecting = TRUE;
    state->consume = consume;
    state->borrowed = FALSE;
    state->progress = FALSE;
    state->called = FALSE;
    state->empty_record = allow_empty;
    status = PerlIO_nbio_read(stream, &probe, 1, &result);
    for (PerlIO *layer = stream; PerlIOValid(layer); layer = PerlIONext(layer)) {
        if (PerlIOBase(layer)->flags & PERLIO_F_ERROR)
            stream_error = TRUE;
    }
    if (!PerlIOValid(stream) || PerlIOBase(stream)->tab != worker_record_table()
        || !(PerlIOBase(stream)->flags & PERLIO_F_CANREAD)) {
        status = PERLIO_NBIO_ERROR;
        result.error = EBADF;
    }
    else if (state->ready && (state->end > state->start || !stream_error)) {
        STRLEN length = state->end - state->start;
        const char *start = SvPVX(state->buffer) + state->start;
        if (PerlIO_isutf8(stream) && !is_utf8_string((const U8 *)start, length)) {
            status = PERLIO_NBIO_ERROR;
#ifdef EILSEQ
            result.error = EILSEQ;
#else
            result.error = EINVAL;
#endif
        }
        else {
            data = sv_2mortal(newSVpvn(start, length));
            if (PerlIO_isutf8(stream))
                SvUTF8_on(data);
            result.transferred = SvUTF8(data)
                ? utf8_length((const U8 *)SvPVX(data), (const U8 *)SvPVX(data) + length) : length;
            status = PERLIO_NBIO_PROGRESS;
            if (consume) {
                state->offset = state->end;
                worker_record_advance_origin(aTHX_ stream);
                worker_record_consumed(aTHX_ stream);
            }
        }
    }
    else if (state->called
             && (status >= 0 || (status == PERLIO_NBIO_ERROR
                                 && result.error == EIO && !stream_error))) {
        if (state->eof) {
            state->offset = SvCUR(state->buffer);
            worker_record_consumed(aTHX_ stream);
            status = PERLIO_NBIO_EOF;
        }
        else if (state->progress)
            status = PERLIO_NBIO_PROGRESS;
    }
    if (status != PERLIO_NBIO_WAIT) {
        result.fd = -1;
        result.events = 0;
    }
    if (status >= 0)
        result.error = 0;
    if (state->borrowed && PerlIOValid(stream)
        && PerlIOBase(stream)->tab == worker_record_table()) {
        state->offset = SvCUR(state->buffer);
        worker_record_consumed(aTHX_ stream);
    }
    SV *record = worker_perlio_result(aTHX_ status, &result, data);
    LEAVE;
    return record;
}
