/*
 *     Entire engagement duration; eleven microseconds.
 *     Hmm; it had felt longer.
 *
 *     [Iain M. Banks, _Excession_, on the ROU Killing Time]
 */

/* The emitter: tree to regnodes.
 *
 * By now the larger decisions have been made. The rewrite pass has
 * settled the shape of the tree, the analysis has chosen a loop
 * instruction for the repeats it could plan and a method for each
 * choice, and the search plan is complete. What is left to decide
 * here is local: which instruction suits a literal or a class, and
 * how to lay the nodes out. This file writes the program the executor
 * runs, in one walk over the tree, and then copies the search plan
 * into the regexp.
 *
 * nurex_emit() returns a fragment for a subtree. It identifies the
 * entry to the code and the node that carries the link to whatever
 * comes next. The caller points that link at the entry of the next
 * fragment. A link is a distance and can only be set once its target
 * exists, so a group links the ends of its alternatives to its exit
 * after the last alternative has been written.
 *
 * Most links are sixteen bits wide. Where a group could
 * outgrow that, its alternatives exit through a nearby LONGJMP: see
 * nurex_relay_exits().
 *
 * The program has the form the old compiler produces, since the same
 * executor runs it and the trie builder, the start class installer
 * and the substring setup in regcomp.c are reused on it. */

/* Choose the instruction for a set whose members are all known now, as
 * opposed to a class that waits for a locale or a run-time property.
 * regcomp.c offers cheaper tests than a bitmap for a single character, a
 * range and some other forms. ANYOF is what is left when none applies. */
static void
S_nurex_plan_set(pTHX_ SV *set, struct regclass_plan *plan)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_SET;

    const UV *bounds = invlist_array(set);
    plan->op = select_regclass(set, NULL, 0, 0, false,
                               invlist_len_(set) == 2, bounds[0],
                               bounds[1] - 1, plan);
    if (plan->op == END)
        plan->op = ANYOF;
}

/* Fill in a node from a plan made by nurex_plan_set(). The plan comes
 * first because the instruction it picks decides how much space the
 * node needs. */
static void
S_nurex_write_set(pTHX_ regnode *out, SV *set, const struct regclass_plan *plan)
{
    PERL_ARGS_ASSERT_NUREX_WRITE_SET;

    OP(out) = plan->op;
    if (plan->op == ANYOF) {
        /* Bitmap construction consumes its reference. */
        SV *remaining = SvREFCNT_inc_simple_NN(set);
        populate_anyof_bitmap_from_invlist(out, &remaining);
        assert(!remaining);
        ANYOF_MATCHES_NONE_OUTSIDE_BITMAP_SET(out);
    }
    else {
        FLAGS(out) = plan->flags;
        if (REGNODE_ARG_LEN(plan->op))
            ARG1u_SET(out, plan->arg);
    }
}

/* What one emit call wrote: 'first' is where it is entered and 'last'
 * is the node whose link the caller sets to whatever comes next. That
 * is not always the last node written. STAR is followed by its
 * operand, and a general loop returns its exit node. */
struct nurex_fragment {
    regnode_offset first, last;
};

/* Offsets that have to be remembered across the walk: by node, the end
 * of each alternative until its group closes and each call until the
 * group it calls has an address; by capture number, the entry of each
 * capture group. The last two exist only when the pattern makes
 * calls. */
struct nurex_layout {
    regnode_offset *arm_tails;
    regnode_offset *calls;
    regnode_offset *entries;
    const U32 *cache_bars; /* See S_nurex_find_cache_bars() */
    regnode_offset start_class;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    SV *source_map;
    SV *rewrite_map;
    SV *pretty_map;
#endif
};

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
/* Offsets survive program growth. Word zero describes the whole
 * regnode. A range of U32_MAX values replaces earlier attribution
 * when the trie builder reuses a slot. */
static void
S_nurex_record_source(pTHX_ SV *map, regnode_offset offset,
                      U32 word, U32 start, U32 end)
{
    const U32 record[] = { (U32)offset, word, start, end };
    sv_catpvn(map, (const char *)record, sizeof(record));
}

static void
S_nurex_record_node_source(pTHX_ SV *map, const struct nurex_tree *tree,
                          const nurex_node *node, regnode_offset offset,
                          U32 word, U32 start, U32 end)
{
    SV **const joined = tree->source_parts && start == node->start && end == node->end
        ? av_fetch(tree->source_parts, node->origin, 0) : NULL;
    if (joined) {
        STRLEN len;
        const char *const parts = SvPV(*joined, len);
        for (STRLEN i = 0; i < len; i += 2 * sizeof(U32)) {
            U32 pair[2];
            Copy(parts + i, pair, sizeof(pair), char);
            S_nurex_record_source(aTHX_ map, offset, word, pair[0], pair[1]);
        }
    } else {
        S_nurex_record_source(aTHX_ map, offset, word, start, end);
    }
}

static bool
S_nurex_verbatim_word(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                      U32 *end)
{
    if (node->kind != NU_LITERAL || tree->source_utf8 != tree->utf8)
        return false;

    *end = node->end;
    SV **const joined = tree->source_parts
        ? av_fetch(tree->source_parts, node->origin, 0) : NULL;
    if (joined) {
        STRLEN len;
        const char *const parts = SvPV(*joined, len);
        U32 boundary = node->start;
        for (STRLEN i = 0; i < len; i += 2 * sizeof(U32)) {
            U32 pair[2];
            Copy(parts + i, pair, sizeof(pair), char);
            if (pair[0] != boundary || pair[1] < pair[0])
                return false;
            boundary = pair[1];
        }
        *end = boundary;
    }

    return *end >= node->start
        && *end - node->start == NUREX_LITERAL(node).match_length
        && memEQ(tree->source + node->start, tree->literals + NUREX_OFFSET(node),
                 NUREX_LITERAL(node).match_length);
}

static void
S_nurex_record_rewrite(pTHX_ SV *map, regnode_offset offset,
                       U32 flags, U32 first, U32 last)
{
    const U32 record[] = { (U32)offset, flags, first, last };
    sv_catpvn(map, (const char *)record, sizeof(record));
}

static void
S_nurex_record_node_rewrite(pTHX_ SV *map, SV *pretty, const struct nurex_tree *tree,
                           const nurex_node *node, regnode_offset offset,
                           bool repeat)
{
    U32 flags = repeat && node->auto_possessive ? NU_REWRITE_POSSESSIVE : 0;
    U32 first = 0, last = 0;
    if (node->origin < tree->debug_rewrite_count) {
        const struct nurex_debug_rewrite *where = &tree->debug_rewrites[node->origin];
        flags |= where->flags;
        if (SvPOK(tree->rewrite_text)) {
            first = where->first;
            last = where->last;
        }
        if (SvPOK(tree->pretty_text) && where->pretty_last > where->pretty_first)
            S_nurex_record_rewrite(aTHX_ pretty, offset, flags,
                                   where->pretty_first, where->pretty_last);
    }
    if (flags || last > first)
        S_nurex_record_rewrite(aTHX_ map, offset, flags, first, last);
}

typedef struct {
    SV *source;
    SV *compact;
    SV *pretty;
} nurex_search_maps;

/* Reserve the all-ones node number for search facts. In the source map
 * the word field distinguishes the facts; in the rendered maps the
 * same key occupies the flags field. */
static void
S_nurex_record_search_node(pTHX_ const struct nurex_tree *tree,
                          const nurex_search_maps *maps, const nurex_node *node,
                          U32 fact, U32 start, U32 end, bool rendered)
{
    S_nurex_record_node_source(aTHX_ maps->source, tree, node, -1, fact, start, end);
    if (!rendered || node->origin >= tree->debug_rewrite_count)
        return;
    const struct nurex_debug_rewrite *span = &tree->debug_rewrites[node->origin];
    if (SvPOK(tree->rewrite_text) && span->last > span->first)
        S_nurex_record_rewrite(aTHX_ maps->compact, -1, fact, span->first, span->last);
    if (SvPOK(tree->pretty_text) && span->pretty_last > span->pretty_first)
        S_nurex_record_rewrite(aTHX_ maps->pretty, -1, fact, span->pretty_first, span->pretty_last);
}

/* The ordinary substring pass keeps one contiguous slice of the
 * literal pool, possibly over several leaves. Verify that every byte
 * of the slice has a source before publishing any ranges. */
static void
S_nurex_record_search_word(pTHX_ const struct nurex_tree *tree,
                          const nurex_search_maps *maps,
                          const nurex_literal_check *check, U32 fact)
{
    const nurex_node *first = tree->nodes[check->id];
    if (!check->bytes || check->assembled || check->choice || first->kind != NU_LITERAL)
        return;
    for (unsigned pass = 0; pass < 2; pass++) {
        STRLEN left = check->bytes;
        STRLEN next = NUREX_OFFSET(first) + check->skip;
        for (U32 i = check->id; i < tree->count && left; i++) {
            const nurex_node *node = tree->nodes[i];
            if (!node->quantified
                && (node->kind == NU_SEQUENCE || node->kind == NU_CHOICE
                    || node->kind == NU_CAPTURE || node->kind == NU_RESET
                    || (node->kind == NU_EVAL && NUREX_EVAL(node).mode != NU_DYNAMIC_EVAL)))
                continue;
            if (node->kind != NU_LITERAL || (node->quantified && i != check->id))
                return;
            if (!NUREX_LITERAL(node).match_length)
                continue;
            const U32 skip = i == check->id ? check->skip : 0;
            const U32 len = NUREX_LITERAL(node).match_length;
            if (skip >= len || NUREX_OFFSET(node) + skip != next)
                return;
            const STRLEN used = MIN(len - skip, left);
            U32 start = node->start;
            U32 end = node->quantified ? MIN(node->quant_start, node->end) : node->end;
            const bool whole = !skip && used == len;
            if (!whole) {
                if (!S_nurex_verbatim_word(aTHX_ tree, node, &end))
                    return;
                start += skip;
                end = start + used;
            }
            if (end <= start)
                return;
            if (pass)
                S_nurex_record_search_node(aTHX_ tree, maps, node, fact, start, end,
                                           whole && !node->quantified);
            next += used;
            left -= used;
        }
        if (left)
            return;
    }
}

#  define NUREX_RECORD_SPAN(offset, node, repeat) STMT_START {             \
    if (layout->source_map && (node)->start < (node)->end) {               \
        S_nurex_record_node_source(aTHX_ layout->source_map, tree, (node), \
                                  (offset), 0, (node)->start, (node)->end); \
        S_nurex_record_node_rewrite(aTHX_ layout->rewrite_map, layout->pretty_map, tree, (node), \
                                   (offset), (repeat));                    \
    }                                                                      \
} STMT_END
#else
#  define NUREX_RECORD_SPAN(offset, node, repeat) NOOP
#endif
#define NUREX_SOURCE_SPAN(offset, node) NUREX_RECORD_SPAN(offset, node, false)

/* Tell the debugger which regnodes a tree node produced, from 'first'
 * up to the emit position. Offsets survive later edits made in place,
 * such as building a trie. */
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
#  define NUREX_AST_EMIT(tree, node, first) STMT_START {                   \
    if ((tree)->debug_ast)                                                 \
        re_printf("REDEBUG EMIT %u %u %u\n", (unsigned)(node)->origin,     \
                  (unsigned)(first), (unsigned)RExC_emit);                 \
} STMT_END
#else
#  define NUREX_AST_EMIT(tree, node, first) NOOP
#endif

/* A general loop can remember the positions at which it has already
 * failed, so that it does not try them again by another route. In
 * (a+b?)*c the WHILEM gets such a cache. That is sound only if two
 * attempts at one position cannot be told apart, and if leaving one out
 * changes nothing else. A backreference, a condition on a capture or a
 * recursion, a call and a code block could tell. A condition that is a
 * lookaround could not, unless it has one of those in it. A verb can cut
 * off what is outside the loop, and it sets $REGERROR. The exception is
 * a (*FAIL) with no argument, which fails and does nothing else. */
static bool
S_nurex_bars_cache(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_BARS_CACHE;

    switch (node->kind) {
        case NU_BACKREF:
        case NU_CALL:
        case NU_EVAL:
            return true;
        case NU_CONDITIONAL:
            return NUREX_REF(node).predicate == NU_TEST_CAPTURE
                || NUREX_REF(node).predicate == NU_TEST_RECURSION
                || NUREX_REF(node).predicate == NU_TEST_ANY_RECURSION;
        case NU_VERB:
            return NUREX_VERB(node) != NU_FAIL || NUREX_LABEL(node);
        default:
            return false;
    }
}

/* The rules in a DEFINE, and a group that is repeated {0}, only run in
 * a call. */
#define NUREX_ONLY_CALLED(node)                                              \
    (!(node)->repeat_max                                                     \
     || ((node)->kind == NU_CONDITIONAL                                      \
         && NUREX_REF(node).predicate == NU_DEFINE))

/* Such a node matters only to a loop that can reach it. Return a table
 * that has, for every index, the first of them from there on, or NULL if
 * there is none. What only runs in a call is left out, since the call
 * itself is in the table. */
static const U32 *
S_nurex_find_cache_bars(pTHX_ const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_FIND_CACHE_BARS;

    U32 *bars = NULL;
    U32 done = 0; /* How many entries are filled in */
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        if (NUREX_ONLY_CALLED(node)) {
            id = node->after - 1;
            continue;
        }
        if (!nurex_bars_cache(node))
            continue;
        if (!bars) {
            Newx(bars, tree->count + 1, U32);
            SAVEFREEPV(bars);
        }
        while (done <= id)
            bars[done++] = id;
    }
    while (bars && done <= tree->count)
        bars[done++] = tree->count;
    return bars;
}

/* Whether such a node has an index from 'from' up to but not including
 * 'to' */
#define NUREX_CACHE_BARRED(layout, from, to)                                 \
    ((layout)->cache_bars && (layout)->cache_bars[from] < (to))

/* Once a loop has met its own minimum, cached failures depend only on
 * the input position, as long as nothing that S_nurex_bars_cache() names
 * can run after a visit of the loop. That covers the loop's own body,
 * what follows the loop, and all of the body of a loop around it, whose
 * next iteration starts at the front. What stands before the loop has
 * run by then, and another alternative runs after the failure.
 * Its enclosing loops must also have fixed remaining bounds after their
 * first iteration.
 *
 * The cache records failures only. What runs after the loop inside a
 * lookahead, an atomic group or a possessive repeat ends where that
 * construct ends, so a failure there depends on nothing further out
 * and the walk can stop.
 *
 * A group that is called needs no more care, since a visit of its loop in
 * a call and one in passing have nothing in common. While a call is open,
 * and that includes (?R) and a pattern that a block returned, cur_eval is
 * set in the matcher. Then WHILEM neither looks for an earlier failure nor
 * lets its own be recorded, also if it fails after the call has returned.
 * A visit in passing has only that after it which follows the loop in the
 * pattern, and if this has a call, S_nurex_bars_cache() names it. */
static bool
S_nurex_cacheable_loop(const struct nurex_tree *tree,
                       const nurex_layout *layout, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_CACHEABLE_LOOP;

    const nurex_node *loop = tree->nodes[id];
    /* A possessive loop ends in SUCCEED whichever way its WHILEM
     * goes, so it has no failures to remember. A repeated assertion
     * is not a loop the cache knows. */
    if (loop->kind == NU_ASSERTION || loop->quantifier_mode == NU_POSSESSIVE
        || NUREX_CACHE_BARRED(layout, id, loop->after))
        return false;

    U32 after = loop->after;
    assert(tree->nodes[0]->kind != NU_SEQUENCE);
    for (U32 at = loop->parent; at; at = tree->nodes[at]->parent) {
        const nurex_node *node = tree->nodes[at];
        /* In /^(a*?)(?!(aa|aaaa)*$)/ the lookahead is tried after
         * each 'a', and without a cache its loop tries every way of
         * splitting the rest each time. A lookbehind is different:
         * its body has to end where the lookbehind stands. */
        if (node->kind == NU_ASSERTION)
            return NUREX_ASSERTION(node) == NU_POSITIVE_LOOKAHEAD
                || NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKAHEAD;
        /* The children of any other node are alternatives. */
        if (node->kind == NU_SEQUENCE
            && NUREX_CACHE_BARRED(layout, after, node->after))
            return false;
        /* (?>A){2,5} commits each A before it counts, so the count
         * is outside the body. */
        if (node->kind == NU_ATOMIC)
            return true;
        if (node->repeat_min > 1
            || (node->repeat_max > 1 && node->repeat_max != REG_INFTY))
            return false;
        if (node->repeat_max > 1 && NUREX_CACHE_BARRED(layout, at, node->after))
            return false;
        if (NUREX_ONLY_CALLED(node))
            return false;
        /* (?:A){2,5}+ commits after it has counted, so its bounds
         * had to pass the test above first. */
        if (node->quantifier_mode == NU_POSSESSIVE)
            return true;
        after = node->after;
    }
    return true;
}

/* The distance from one regnode to another. A link outside the program,
 * or one whose distance is not between min and max, would send the
 * executor somewhere arbitrary, so it is a panic and not an assertion. */
static I32
S_nurex_checked_jump(pTHX_ RExC_state_t *pRExC_state, regnode_offset from,
                     regnode_offset to, I32 min, I32 max)
{
    PERL_ARGS_ASSERT_NUREX_CHECKED_JUMP;

    if (from <= 0 || to <= 0 || from >= RExC_emit || to >= RExC_emit
        || to - from < min || to - from > max)
        FAIL3("panic: regex jump from node %" IVdf " to node %" IVdf
              " out of range", (IV)from, (IV)to);
    return (I32)(to - from);
}

/* Point the "next" link of 'from' at 'to'. Links run forwards. Most
 * instructions keep the distance in sixteen bits; the callers arrange a
 * long jump where that could overflow, so exceeding the limit here is
 * a bug in the layout. */
static void
S_nurex_link(pTHX_ RExC_state_t *pRExC_state, regnode_offset from,
              regnode_offset to)
{
    PERL_ARGS_ASSERT_NUREX_LINK;

    const I32 offset = nurex_checked_jump(pRExC_state, from, to, 1, I32_MAX);
    regnode *node = REGNODE_p(from);
    if (!REGNODE_OFF_BY_ARG(OP(node)) && offset > U16_MAX)
        FAIL3("panic: regex jump from node %" IVdf " to node %" IVdf
              " out of range", (IV)from, (IV)to);
    REGNODE_NEXT_OFFSET_SET(node, offset);
}

/* Append one instruction with 'extra' further regnodes of argument
 * space, and return its offset. The program can move when it grows.
 * Hold the offset, and take a pointer only when about to use it. */
static regnode_offset
S_nurex_emit_node(pTHX_ RExC_state_t *pRExC_state, U8 op, STRLEN extra)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_NODE;

    const regnode_offset pos = REGNODE_GUTS(pRExC_state, op, extra);
    FILL_NODE(pos, op);
    RExC_emit = pos + NODE_STEP_REGNODE + extra;
    return pos;
}

/* Emit one instruction that matches a single character from 'set'. */
static regnode_offset
S_nurex_emit_set(pTHX_ RExC_state_t *pRExC_state, SV *set)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_SET;

    struct regclass_plan plan = { 0 };
    nurex_plan_set(set, &plan);
    const regnode_offset off = nurex_emit_node(pRExC_state, plan.op,
                                               REGNODE_ARG_LEN(plan.op));
    nurex_write_set(REGNODE_p(off), set, &plan);
    return off;
}

/* Keep arm exits within reach while the group is still growing. Leave
 * half the short offset range for the next arm. Only the shared LONGJMP
 * needs patching once the group exit is known. Branches skip over it. */
static void
S_nurex_relay_exits(pTHX_ RExC_state_t *pRExC_state, nurex_layout *layout,
                    nurex_node * const *nodes, U32 first, U32 after, bool nested)
{
    PERL_ARGS_ASSERT_NUREX_RELAY_EXITS;

    const regnode_offset jump = reg1node(pRExC_state, LONGJMP, 0);
    for (U32 arm = first; arm < after;
         arm = nurex_next_arm(nodes, arm, after, nested))
    {
        nurex_link(pRExC_state, layout->arm_tails[arm], jump);
        layout->arm_tails[arm] = 0;
    }
    layout->arm_tails[first] = jump;
}

/* What kind of word an alternative starts with, for a trie built from
 * part of a choice: EXACT, EXACTFAA, EXACTFU or one of the simple folding
 * kinds. Zero means that it has no such word, or does not fit in a short
 * link. A folded word that contains a sharp s in a pattern that is not
 * UTF-8 is left out: it folds to two characters, and the trie builder
 * converts such a pattern one character at a time. */
static U8
S_nurex_arm_trie_type(const struct nurex_tree *tree, U32 arm)
{
    PERL_ARGS_ASSERT_NUREX_ARM_TRIE_TYPE;

    nurex_node * const *nodes = tree->nodes;
    const nurex_arm entry = nurex_arm_prefix(nodes, arm);
    if (!entry.prefix || nurex_needs_long_link(nodes, arm))
        return 0;

    const nurex_node *word = nodes[entry.prefix];
    const U16 family = nurex_trie_word_type(tree, word);
    const U16 type = TRIE_FINAL_TYPE(family);
    if (TRIE_TYPE_IS_SIMPLE_FOLD(type))
        return (U8)type;
    if (type != EXACT && type != EXACTFAA && type != EXACTFU)
        return 0;
    if (type != EXACT && !tree->utf8
        && memchr(tree->literals + NUREX_OFFSET(word), LATIN_SMALL_LETTER_SHARP_S,
                  NUREX_LITERAL(word).match_length))
        return 0;
    return (U8)type;
}

/* Whether one alternative can join a trie built from part of a choice,
 * and if so what kind of word it adds. An alternative that is a single
 * word, with nothing after it and no capture, always can. One that goes
 * on after its word can only as part of a stretch that
 * nurex_plan_partial_tries() has marked. */
static U8
S_nurex_partial_trie_type(const struct nurex_tree *tree, U32 arm)
{
    PERL_ARGS_ASSERT_NUREX_PARTIAL_TRIE_TYPE;

    nurex_node * const *nodes = tree->nodes;
    if (!tree->analysis[arm].partial_jump
        && (nurex_arm_prefix(nodes, arm).continuation != nodes[arm]->after
            || nodes[arm]->capture_floor != nodes[arm]->last_capture))
        return 0;
    return nurex_arm_trie_type(tree, arm);
}

/* Whether two words differ as the trie would see them. Under a folding
 * family in a pattern that is not UTF-8 the bytes are still as written,
 * so compare them without regard to case. */
static bool
S_nurex_distinct_trie_words(const struct nurex_tree *tree,
                             const nurex_node *a, const nurex_node *b, U8 family)
{
    PERL_ARGS_ASSERT_NUREX_DISTINCT_TRIE_WORDS;

    const STRLEN len = NUREX_LITERAL(a).match_length;
    if (len != NUREX_LITERAL(b).match_length)
        return true;
    const U8 *x = (const U8 *)tree->literals + NUREX_OFFSET(a);
    const U8 *y = (const U8 *)tree->literals + NUREX_OFFSET(b);
    if (family == EXACT || tree->utf8)
        return memNE(x, y, len);
    for (STRLEN i = 0; i < len; i++) {
        if (toLOWER_L1(x[i]) != toLOWER_L1(y[i]))
            return true;
    }
    return false;
}

/* The same conditions that the old compiler puts on building a trie from
 * branches: the optimisation is compiled in, ${^RE_TRIE_MAXBUF} is not
 * negative, and no (*THEN) depends on the branches staying as they are. */
static bool
S_nurex_partial_tries_enabled(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARTIAL_TRIES_ENABLED;

    if (!PERL_ENABLE_TRIE_OPTIMISATION || (RExC_seen & REG_CUTGROUP_SEEN))
        return false;
    SV * const limit = get_sv(RE_TRIE_MAXBUF_NAME, GV_ADD);
    if (!SvIOK(limit))
        sv_setiv(limit, RE_TRIE_MAXBUF_INIT);
    return SvIV(limit) >= 0;
}

/* Mark the stretches of a choice that nurex_emit_partial_tries() can hand
 * to the trie builder although some of the words in them do not end their
 * alternative, as in \d|foo\w|bar.*|baz. An empty alternative can be a word
 * of the trie too, but not the first. It matches before any text is looked
 * at, so there a trie would only delay it. A stretch in which one word is
 * the start of a longer one stays as branches, and so does one in which all
 * the words are the same. See nurex_has_prefix_word().
 *
 * The emitter has to know before it writes the first of the
 * alternatives, since the word must keep a node of its own. */
static void
S_nurex_plan_partial_tries(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_PARTIAL_TRIES;

    struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node * const *nodes = tree->nodes;
    if (!nurex_partial_tries_enabled(pRExC_state))
        return;
    for (U32 id = 0; id < tree->count; id++) {
        const U32 choice = tree->analysis[id].alternatives;
        if (!choice || tree->choices[choice].method != NU_BRANCHES)
            continue;

        const U32 after = nodes[id]->after;
        U32 first = id + 1;
        U32 count = 0;
        U8 family = 0;
        bool continues = false;
        bool distinct = false;
        for (U32 arm = first; ; arm = nodes[arm]->after) {
            const bool empty = arm < after && arm + 1 == nodes[arm]->after;
            const U8 type = arm == after ? 0
                          : empty ? family : nurex_arm_trie_type(tree, arm);
            if (!type || type != family) {
                if (continues && distinct && count >= NUREX_JUMP_WORDS_MIN
                    && !nurex_has_prefix_word(tree, first, arm, false, count, family))
                {
                    for (U32 i = first; i < arm; i = nodes[i]->after)
                        tree->analysis[i].partial_jump = true;
                }
                if (arm == after)
                    break;
                first = arm;
                family = type;
                count = 0;
                continues = false;
                distinct = false;
            }
            if (!type)
                continue;
            count++;
            if (empty) {
                distinct = true;
                continue;
            }
            if (nurex_arm_prefix(nodes, arm).continuation != nodes[arm]->after)
                continues = true;
            if (arm != first && !distinct)
                distinct = nurex_distinct_trie_words(tree, nodes[first + 1],
                                                     nodes[arm + 1], family);
        }
    }
}

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
static void
S_nurex_record_trie_source(pTHX_ RExC_state_t *pRExC_state, const nurex_layout *layout,
                          const regnode *base, U32 slot,
                          U32 first, U32 after, bool nested)
{
    const struct nurex_tree *tree = pRExC_state->nurex;
    SV *const map = layout->source_map;
    nurex_node * const *nodes = tree->nodes;
    const reg_trie_data *const trie = (const reg_trie_data *)RExC_rxi->data->data[slot];
    const regnode *dispatch = base;
    const bool prefix = REGNODE_TYPE(OP(base)) == EXACT
                     && trie->prefixlen_chars;
    if (prefix)
        dispatch = regnext((regnode *)base);
    if (!dispatch || REGNODE_TYPE(OP(dispatch)) != TRIE
        || TRIE_DATA_SLOT(dispatch) != slot) {
        /* An all-prefix trie can leave only an EXACT. */
        if (!prefix || trie->maxlen)
            return;
        dispatch = NULL;
    }

    if (prefix) {
        S_nurex_record_source(aTHX_ map, REGNODE_OFFSET(base), 0, U32_MAX, U32_MAX);
        S_nurex_record_rewrite(aTHX_ layout->rewrite_map, REGNODE_OFFSET(base),
                              NU_REWRITE_TRIE_PREFIX, 0, 0);
    }
    if (dispatch) {
        S_nurex_record_source(aTHX_ map, REGNODE_OFFSET(dispatch), 0, U32_MAX, U32_MAX);
        S_nurex_record_rewrite(aTHX_ layout->rewrite_map, REGNODE_OFFSET(dispatch),
                              NU_REWRITE_TRIE, 0, 0);
    }

    U32 word = 0;
    for (U32 arm = first; arm < after; arm = nurex_next_arm(nodes, arm, after, nested)) {
        ++word;
        const nurex_node *part = arm + 1 == nodes[arm]->after ? nodes[arm] : nodes[arm + 1];
        U32 word_end;
        /* Trie prefix lengths can index the source only when the word
         * has an identical spelling in the program's encoding. */
        if (prefix && !TRIE_IS_FOLDED(trie)
            && S_nurex_verbatim_word(aTHX_ tree, part, &word_end)
            && STR_LEN(base) <= word_end - part->start)
        {
            const U32 suffix = part->start + STR_LEN(base);
            S_nurex_record_source(aTHX_ map, REGNODE_OFFSET(base), 0, part->start, suffix);
            if (dispatch) {
                S_nurex_record_source(aTHX_ map, REGNODE_OFFSET(dispatch), 0, suffix, word_end);
                S_nurex_record_source(aTHX_ map, REGNODE_OFFSET(dispatch), word, suffix, word_end);
            }
            continue;
        }
        if (prefix) {
            S_nurex_record_node_source(aTHX_ map, tree, part, REGNODE_OFFSET(base),
                                      0, part->start, part->end);
        }
        if (dispatch) {
            S_nurex_record_node_source(aTHX_ map, tree, part, REGNODE_OFFSET(dispatch),
                                      0, part->start, part->end);
            S_nurex_record_node_source(aTHX_ map, tree, part, REGNODE_OFFSET(dispatch),
                                      word, part->start, part->end);
        }
    }
}
#endif

/* A choice that could not become one trie may still hold consecutive
 * alternatives that are plain words of one kind, as in
 * foo|bar|\d+|baz|quux. Hand each such stretch of two or more words
 * that are not all the same to the trie builder, and each stretch marked
 * by nurex_plan_partial_tries(). The branches have already been emitted,
 * so a stretch qualifies only if the builder can rewrite it in place: it
 * must fit in a short link, leave room for the trie node, and not hold the
 * node chosen as the start class. 'pending' is the first alternative to
 * look at and 'branch' is its BRANCH. */
static void
S_nurex_emit_partial_tries(pTHX_ RExC_state_t *pRExC_state,
                            const nurex_layout *layout, U32 pending, U32 after,
                            regnode_offset start, regnode_offset branch,
                            regnode_offset end)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_PARTIAL_TRIES;

    const struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node * const *nodes = tree->nodes;
    regnode * const start_branch = REGNODE_p(start);
    regnode * const tail = REGNODE_p(end);
    /* The BRANCH of 'arm', or the end of the choice after the last. */
    regnode *next = REGNODE_p(branch);
    regnode *first_branch = next;
    U32 first = pending;
    PERL_IF_DEBUGGING(U32 last = pending);
    U8 family = 0;
    bool jump = false;
    U32 count = 0;
    STRLEN octets = 0;
    bool distinct = false;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    for (U32 arm = pending; ; arm = nodes[arm]->after, next = regnext(next)) {
        const bool marked = arm < after && tree->analysis[arm].partial_jump;
        const bool empty = marked && arm + 1 == nodes[arm]->after;
        const U8 type = arm == after ? 0
                      : empty ? family : nurex_partial_trie_type(tree, arm);
        assert(arm == after ? next == tail : next < tail);
        if (!type || type != family || count == U16_MAX) {
            if (distinct && count >= (jump ? NUREX_JUMP_WORDS_MIN : 2)) {
                const regnode_offset first_word
                    = REGNODE_OFFSET(REGNODE_AFTER(first_branch));
                /* Leave room for a long trie even if the builder extracts
                 * a prefix as large as the first literal. */
                const regnode *prefix_end = REGNODE_AFTER(REGNODE_p(first_word));
                const Size_t min_room = sizeof(tregnode_LTRIE) / sizeof(regnode);
                if (next - first_branch <= U16_MAX
                    && next - prefix_end >= (SSize_t)min_room
                    /* The word of the first alternative leaves room for a
                     * TRIE but not always for an LTRIE. */
                    && (!jump || tail - first_branch <= U16_MAX)
                    && (layout->start_class < first_word
                        || layout->start_class >= REGNODE_OFFSET(next))
                    /* The builder recognizes BRANCH as a following branch. */
                    && (first_branch != start_branch || (next != tail && OP(next) == BRANCH)))
                {
                    regnode *entry = first_branch;
                    for (U32 i = first; i < arm; i = nodes[i]->after) {
                        if (i + 1 < nodes[i]->after && nodes[i + 1]->op == EXACTF)
                            OP(REGNODE_AFTER(entry)) = EXACTFU;
                        entry = regnext(entry);
                    }
                    DEBUG_OPTIMISE_r(re_printf(
                        "nurex partial %strie: %u words, %zu bytes, %s, arms #%u..#%u\n",
                        jump ? "jump " : "",
                        (unsigned)count, (Size_t)octets, REGNODE_NAME(family),
                        (unsigned)first, (unsigned)last));
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
                    const regnode *base = first_branch == start_branch && OP(next) != BRANCH
                                        ? first_branch : REGNODE_AFTER(first_branch);
                    const U32 slot = RExC_rxi->data ? RExC_rxi->data->count : 1;
                    const bool made =
#endif
                        make_trie(pRExC_state, start_branch, first_branch, next, tail,
                                  NULL, count, octets, family, 0);
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
                    if (made && layout->source_map)
                        S_nurex_record_trie_source(aTHX_ pRExC_state, layout,
                                                  base, slot, first, arm, false);
#endif
                }
            }
            if (arm == after)
                break;
            first = arm;
            first_branch = next;
            family = type;
            count = 0;
            octets = 0;
            distinct = false;
            jump = false;
        }
        if (type) {
            const nurex_node *word = nodes[arm + 1];
            PERL_IF_DEBUGGING(last = arm;)
            jump |= marked;
            if (empty)
                distinct = true;
            else
                octets += NUREX_LITERAL(word).match_length;
            if (count && !distinct)
                distinct = nurex_distinct_trie_words(tree, nodes[first + 1],
                                                     word, family);
            count++;
        }
    }
}

/* Emit a group and its alternatives.
 *
 * A group with one alternative and no wrapper of its own emits just
 * that alternative. Otherwise the layout is OPEN, if the group
 * captures, then the body, then one closing node: CLOSE, the end of a
 * lookaround or atomic group, TAIL, or END for the whole pattern.
 *
 * The body depends on the method the analysis chose for the choice. A
 * set of single characters becomes one class node. A single word is
 * emitted as it stands. Everything else is a chain of BRANCH nodes,
 * one for each alternative, each linked to the next and each
 * alternative's end linked to the closing node. For the trie methods
 * that chain is then handed to the trie builder in regcomp.c, which
 * rewrites it in place. */
static nurex_fragment
S_nurex_emit_group(pTHX_ RExC_state_t *pRExC_state, U32 id,
                   nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_GROUP;

    const struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node * const *nodes = tree->nodes;
    const nurex_node *node = nodes[id];
    const nurex_node_analysis *analysis = &tree->analysis[id];
    const bool capture = node->kind == NU_CAPTURE && !analysis->repeat_op;
    const bool subpattern = node->kind == NU_ASSERTION || node->kind == NU_ATOMIC
                          || (node->kind == NU_SCRIPT_RUN && NUREX_ATOMIC_RUN(node));
    const bool multi = nodes[id + 1]->after < node->after;
    if (id && !capture && !subpattern && !multi)
        return nurex_emit(pRExC_state, id + 1, layout);

    const regnode_offset start = RExC_emit;
    regnode_offset previous = capture
                            ? reg1node(pRExC_state, OPEN, NUREX_CAPTURE_ID(node))
                            : 0;
    const regnode_offset first_branch = RExC_emit;
    const nurex_choice_plan *plan = analysis->alternatives
                                 ? &tree->choices[analysis->alternatives] : NULL;
    const bool as_set = plan && plan->method == NU_WORD_SET;
    const bool single_word = plan && plan->method == NU_SINGLE_WORD;
    const bool words = plan && plan->method == NU_WORD_TRIE;
    const bool as_trie = words || (plan && plan->method == NU_JUMP_TRIE);
    const bool nested = as_trie && plan->group.nested;
    const bool branched = multi && !as_set && !single_word;
    const bool partial = branched && !as_trie && !NUREX_PENDING_FOLD(tree)
                      && nurex_partial_tries_enabled(pRExC_state);
    const U32 first_arm = nested ? nurex_leaf_arm(nodes, id + 1, node->after)
                                 : id + 1;
    U32 pending = first_arm;
    regnode_offset pending_branch = first_branch;
    const I32 outer_capture = RExC_nestroot;
    if (capture) {
        NUREX_SOURCE_SPAN(start, node);
        if (layout->entries)
            layout->entries[NUREX_CAPTURE_ID(node)] = start;
        if (!outer_capture)
            RExC_nestroot = NUREX_CAPTURE_ID(node);
    }
    if (!branched) {
        nurex_fragment body;
        if (as_set) {
            body.first = body.last = nurex_emit_set(pRExC_state, plan->set);
            NUREX_SOURCE_SPAN(body.first, node);
        }
        else
            body = nurex_emit(pRExC_state, id + 1, layout);
        if (previous)
            nurex_link(pRExC_state, previous, body.first);
        /* A terminal choice already has one exit shared by all arms.
         * At the root its only successor would be END. Use that slot
         * for END itself, keeping every branch and trie jump intact. */
        if (!id && OP(REGNODE_p(body.last)) == TAIL) {
            assert(body.last + 1 == RExC_emit);
            OP(REGNODE_p(body.last)) = END;
            return body;
        }
        previous = body.last;
    }
    else {
        for (U32 arm = first_arm; arm < node->after;
             arm = nurex_next_arm(nodes, arm, node->after, nested))
        {
            /* The trie replaces the first branch. If it extracts the
             * whole first word as a common prefix, only the branch
             * itself is left for the TRIE or LTRIE before its jump. */
            const U32 span = as_trie && arm == first_arm ? id : arm;
            const bool wide = nurex_needs_long_link(nodes, span);
            /* Start a relay before the pending exits get out of reach
             * of a short link: at half its range, so that the next
             * alternative still has the other half to grow into. */
            if (arm != pending
                && (wide || RExC_emit - layout->arm_tails[pending] > U16_MAX / 2))
            {
                nurex_relay_exits(pRExC_state, layout, nodes, pending,
                                  arm, nested);
                pending = arm;
                pending_branch = RExC_emit;
            }
            const regnode_offset branch = wide
                ? reg2node(pRExC_state, BRANCHJ, 0, 0)
                : reg1node(pRExC_state, BRANCH, 0);
            BRANCH_CAPTURE_FLOOR_SET(REGNODE_p(branch), nodes[arm]->capture_floor);
            BRANCH_LAST_CAPTURE_SET(REGNODE_p(branch), nodes[arm]->last_capture);
            if (previous)
                nurex_link(pRExC_state, previous, branch);
            const bool empty = arm + 1 == nodes[arm]->after;
            const bool literal = (words && !empty)
                              || (partial && nurex_partial_trie_type(tree, arm)
                                  && nurex_arm_prefix(nodes, arm).continuation
                                     == nodes[arm]->after);
            const U32 entry = literal ? arm + 1 : arm;
            layout->arm_tails[arm] =
                nurex_emit(pRExC_state, entry, layout).last;
            if (as_trie && !empty && nodes[arm + 1]->op == EXACTF)
                OP(REGNODE_AFTER(REGNODE_p(branch))) = EXACTFU;
            previous = branch;
        }
    }

    const U8 end_op = nurex_is_lookbehind(node) ? LOOKBEHIND_END
                    : subpattern ? SUCCEED : id ? TAIL : END;
    const regnode_offset end = capture
                            ? reg1node(pRExC_state, CLOSE, NUREX_CAPTURE_ID(node))
                            : reg_node(pRExC_state, end_op);
    if (capture)
        NUREX_SOURCE_SPAN(end, node);
    nurex_link(pRExC_state, previous, end);
    if (branched) {
        for (U32 arm = first_arm; arm < node->after;
             arm = nurex_next_arm(nodes, arm, node->after, nested))
        {
            const regnode_offset tail = layout->arm_tails[arm];
            if (arm >= pending)
                nurex_link(pRExC_state, tail, end);
            else if (tail)
                nurex_link(pRExC_state, tail, end);
        }
    }
    RExC_nestroot = outer_capture;
    if (as_trie) {
        regnode *first = REGNODE_p(first_branch);
        regnode *exit_node = REGNODE_p(end);
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
        const U32 slot = RExC_rxi->data ? RExC_rxi->data->count : 1;
        const bool made =
#endif
            make_trie(pRExC_state, first, first, exit_node, exit_node, NULL,
                      plan->group.count, plan->group.octets, plan->literal_type, 0);
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
        if (made && layout->source_map)
            S_nurex_record_trie_source(aTHX_ pRExC_state, layout, first,
                                      slot, first_arm, node->after, nested);
#endif
    }
    else if (partial) {
        /* Earlier arms use relays. Their offsets no longer identify
         * individual exits, and their words do not link to the group end. */
        nurex_emit_partial_tries(pRExC_state, layout, pending,
                                 node->after, first_branch, pending_branch, end);
    }
    if (as_set || as_trie || single_word) {
        if (id == pRExC_state->nurex->search.start_class)
            layout->start_class = first_branch;
    }
    else if (!id && branched)
        RExC_seen |= REG_TOP_LEVEL_BRANCHES_SEEN;
    const nurex_fragment result = { start, end };
    return result;
}

/* Backtracking past the wrapper restores the captures made by its
 * body. */
static void
S_nurex_subpattern_captures(pTHX_ RExC_state_t *pRExC_state,
                            regnode_offset start, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_SUBPATTERN_CAPTURES;

    regnode * const wrapper = REGNODE_p(start);
    if (node->last_capture > node->capture_floor) {
        SUBPATTERN_FIRST_CAPTURE_SET(wrapper, node->capture_floor + 1);
        SUBPATTERN_LAST_CAPTURE_SET(wrapper, node->last_capture);
    }
}

/* Emit a lookaround or an atomic group. The wrapper is IFMATCH, UNLESSM
 * or SUSPEND, the body follows it directly, and the body's own
 * terminator returns to the wrapper, so the wrapper is both the entry
 * and the node the caller links from. A lookbehind also records how far
 * back it may have to start. A body with nothing in it cannot be entered
 * that way, so it becomes the constant it stands for: NOTHING for a
 * positive test and OPFAIL for a negative one. A fold can go over a NOTHING,
 * but not over a lookaround, so where that matters use a fold break. */
static nurex_fragment
S_nurex_emit_subpattern(pTHX_ RExC_state_t *pRExC_state, U32 id,
                       nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_SUBPATTERN;

    const nurex_node *node = pRExC_state->nurex->nodes[id];
    const bool behind = nurex_is_lookbehind(node);
    const bool atomic = node->kind != NU_ASSERTION;
    const bool positive = atomic || NUREX_ASSERTION(node) == NU_POSITIVE_LOOKAHEAD
                                || NUREX_ASSERTION(node) == NU_POSITIVE_LOOKBEHIND;
    if (node->after == id + 2) {
        /* Preserve the executor's behavior for an empty test under LOGICAL. */
        const bool fold_break = positive && !atomic
                                && NUREX_PENDING_FOLD(pRExC_state->nurex);
        const regnode_offset empty = positive
            ? reg_node(pRExC_state, fold_break ? TAIL : NOTHING)
            : reg1node(pRExC_state, OPFAIL, 0);
        if (fold_break)
            FOLD_BREAK_SET(REGNODE_p(empty));
        const nurex_fragment result = { empty, empty };
        return result;
    }

    const U8 op = atomic ? SUSPEND : positive ? IFMATCH : UNLESSM;
    const regnode_offset start = reg2node(pRExC_state, op, 0, 0);
    if (behind) {
        const nurex_node_analysis *analysis = &pRExC_state->nurex->analysis[id];
        if (analysis->lookbehind_min > analysis->lookbehind_max)
            reg1node(pRExC_state, OPFAIL, 0);
        else {
            LOOKBEHIND_MAX_CHARS_SET(REGNODE_p(start), analysis->lookbehind_max);
            LOOKBEHIND_EXTRA_STARTS_SET(REGNODE_p(start),
                            analysis->lookbehind_max - analysis->lookbehind_min);
            /* A byte string has at most the starts that any other has, so the
             * body can begin by leaving out some. */
            if (NUREX_BYTE_MOST(node)) {
                const U16 least = MAX(NUREX_BYTE_LEAST(node), analysis->lookbehind_min);
                const U16 most = MIN(NUREX_BYTE_MOST(node), analysis->lookbehind_max);
                if (least != analysis->lookbehind_min || most != analysis->lookbehind_max) {
                    const regnode_offset limit =
                        reg1node(pRExC_state, LOOKBEHIND_START, 0);
                    LOOKBEHIND_START_SET(REGNODE_p(limit), least, most);
                    NEXT_OFF_set(REGNODE_p(limit), RExC_emit - limit);
                }
            }
        }
    }

    /* The executor enters the body immediately after the wrapper op. Its
     * terminator returns control to the wrapper's continuation. */
    nurex_emit_group(pRExC_state, id, layout);
    nurex_subpattern_captures(pRExC_state, start, node);
    const nurex_fragment result = { start, start };
    return result;
}

/* Emit a script run: SROPEN, the body, SRCLOSE. The atomic form puts the
 * body inside SUSPEND as well. */
static nurex_fragment
S_nurex_emit_script_run(pTHX_ RExC_state_t *pRExC_state, U32 id,
                        nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_SCRIPT_RUN;

    const nurex_node *node = pRExC_state->nurex->nodes[id];
    const regnode_offset start = reg_node(pRExC_state, SROPEN);
    const nurex_fragment body = NUREX_ATOMIC_RUN(node)
        ? nurex_emit_subpattern(pRExC_state, id, layout)
        : nurex_emit_group(pRExC_state, id, layout);
    const regnode_offset end = reg_node(pRExC_state, SRCLOSE);
    nurex_link(pRExC_state, start, body.first);
    nurex_link(pRExC_state, body.last, end);
    const nurex_fragment result = { start, end };
    return result;
}

/* A named call uses the first definition. A value lookup must let the
 * executor choose among all definitions that share the name. */
static U32
S_nurex_capture_operand(pTHX_ RExC_state_t *pRExC_state, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_CAPTURE_OPERAND;

    if (!NUREX_REF(node).name)
        return NUREX_REF(node).target;
    SV *captures = nurex_named_captures(pRExC_state, NUREX_REF(node).name);
    assert(captures);
    return S_reg_add_sv_data(aTHX_ pRExC_state, captures);
}

/* Emit a backtracking verb. Its label, if it has one, goes into the
 * regexp's data array and the instruction holds the slot. */
static void
S_nurex_emit_verb(pTHX_ RExC_state_t *pRExC_state, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_VERB;

    /* In the order of enum nurex_verb. */
    static const U8 ops[] = { ACCEPT, OPFAIL, MARKPOINT, COMMIT, PRUNE, CUTGROUP, SKIP };
    const U8 op = ops[NUREX_VERB(node)];
    SV * const label = NUREX_LABEL(node);
    const U32 slot = label ? S_reg_add_sv_data(aTHX_ pRExC_state, label) : 0;
    const regnode_offset verb = op == ACCEPT
                              ? reg2node(pRExC_state, ACCEPT, slot, RExC_nestroot)
                              : reg1node(pRExC_state, op, slot);
    VERB_HAS_ARG_SET(REGNODE_p(verb), cBOOL(label));
    /* The matcher closes the groups around an ACCEPT, and takes any
     * group numbered above the last one opened before it as not
     * enclosing it. */
    if (op == ACCEPT)
        ACCEPT_LAST_CAPTURE_SET(REGNODE_p(verb), node->capture_floor);
}

/* Emit the test of a conditional group. A lookaround or a code block is
 * emitted as itself after LOGICAL, which tells the executor to keep the
 * outcome as a truth value and not to act on it. The other tests are one
 * instruction each: whether a capture has matched, whether we are inside
 * a recursion, or (DEFINE), which is never true. */
static nurex_fragment
S_nurex_emit_condition_test(pTHX_ RExC_state_t *pRExC_state, U32 id,
                           nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_CONDITION_TEST;

    const nurex_node *node = pRExC_state->nurex->nodes[id];
    const U8 predicate = NUREX_REF(node).predicate;
    if (predicate == NU_TEST_ASSERTION || predicate == NU_TEST_EVAL) {
        const regnode_offset logical = reg_node(pRExC_state, LOGICAL);
        LOGICAL_MODE_SET(REGNODE_p(logical),
            (predicate == NU_TEST_ASSERTION && !node->clear_captures)
            ? (1 | LOGICAL_KEEPS_CAPTURES) : 1);
        const nurex_fragment assertion = nurex_emit(pRExC_state, id + 1, layout);
        nurex_link(pRExC_state, logical, assertion.first);
        const nurex_fragment result = { logical, assertion.last };
        return result;
    }

    U8 op;
    U32 operand = NUREX_REF(node).target;
    switch (predicate) {
        case NU_TEST_CAPTURE:
            op = NUREX_REF(node).name ? GROUPPN : GROUPP;
            operand = nurex_capture_operand(pRExC_state, node);
            break;
        case NU_TEST_ANY_RECURSION:
            op = INSUBP;
            break;
        case NU_TEST_RECURSION:
            op = INSUBP;
            operand++; /* INSUBP uses zero for any recursion. */
            break;
        case NU_DEFINE:
            op = DEFINEP;
            break;
        default:
            NOT_REACHED;
    }
    const regnode_offset test = reg1node(pRExC_state, op, operand);
    /* A numbered recursion test names a capture number, which the arms
     * of a branch reset share. A named one means that definition only. */
    if (predicate == NU_TEST_RECURSION && NUREX_REF(node).name)
        INSUBP_IS_NAMED_SET(REGNODE_p(test), TRUE);
    const nurex_fragment result = { test, test };
    return result;
}

/* Emit a conditional group. The layout is
 *
 *     test  IFTHEN  yes-arm  LONGJMP  [IFTHEN  no-arm]  TAIL
 *
 * The first IFTHEN links to where the false case continues: the second
 * IFTHEN if there is a no-arm, and TAIL otherwise. LONGJMP takes the
 * yes-arm past the no-arm to TAIL. */
static nurex_fragment
S_nurex_emit_conditional(pTHX_ RExC_state_t *pRExC_state, U32 id,
                        nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_CONDITIONAL;

    nurex_node * const *nodes = pRExC_state->nurex->nodes;
    const nurex_node *node = nodes[id];
    const nurex_fragment test = nurex_emit_condition_test(pRExC_state, id, layout);
    const regnode_offset dispatch = reg1node(pRExC_state, IFTHEN, 0);
    nurex_link(pRExC_state, test.last, dispatch);

    const U32 yes = nurex_conditional_first_arm(nodes, id);
    const nurex_fragment yes_body = nurex_emit(pRExC_state, yes, layout);
    const regnode_offset jump = reg1node(pRExC_state, LONGJMP, 0);
    nurex_link(pRExC_state, yes_body.last, jump);

    const U32 no = nodes[yes]->after;
    const bool has_no = no < node->after;
    const regnode_offset otherwise = RExC_emit;
    regnode_offset no_tail = 0;
    if (has_no) {
        /* IFTHEN skips this marker before entering the false arm. */
        reg1node(pRExC_state, IFTHEN, 0);
        no_tail = nurex_emit(pRExC_state, no, layout).last;
    }

    const regnode_offset end = reg_node(pRExC_state, TAIL);
    nurex_link(pRExC_state, dispatch, otherwise);
    nurex_link(pRExC_state, jump, end);
    if (has_no) {
        nurex_link(pRExC_state, otherwise, end);
        nurex_link(pRExC_state, no_tail, end);
    }
    const nurex_fragment result = { test.first, end };
    return result;
}

/* Try to emit a class as something cheaper than a general ANYOF, such
 * as a POSIX class, a masked byte test, a range, any character, or a
 * set that lies wholly above the bitmap. Returns false, having emitted
 * nothing, when only the general form will do. That includes any class
 * whose members depend on the locale or on a property defined at run
 * time in a way the cheaper instructions cannot express. A class that
 * can match nothing becomes OPFAIL, but only when the caller says with
 * can_fail that it may. */
static bool
S_nurex_emit_special_set(pTHX_ RExC_state_t *pRExC_state,
                         const resolved_regclass *resolved, SV *set,
                         SV *utf8_only, U8 flags, bool depends, bool can_fail)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_SPECIAL_SET;

    if ((flags & ANYOFL_UTF8_LOCALE_REQD)
        || (!depends && (flags & ANYOF_WARN_SUPER__shared)))
        return false;

    const U32 dependency = resolved->runtime_defns ? HAS_USER_DEFINED_PROPERTY
        : depends ? HAS_D_RUNTIME_DEPENDENCY
        : (resolved->posixl || resolved->locale_only || (flags & ANYOFL_FOLD))
            ? HAS_L_RUNTIME_DEPENDENCY : 0;
    struct regclass_plan plan = { 0 };
    U8 op = select_basic_regclass(set, resolved->locale_only, dependency,
                                  resolved->posixl, resolved->invert, &plan);
    if ((op == OPFAIL && !can_fail) || (op == END && resolved->runtime_defns))
        return false;

    bool high_set = false;
    regnode_offset off = -1;
    if (op == END && set && invlist_len_(set) && !resolved->invert
        && !resolved->posixl && !resolved->locale_only && !(flags & ANYOF_LOCALE_FLAGS))
    {
        const UV low = invlist_lowest(set);
        const UV high = invlist_highest(set);
        /* Under /l this may not be left to ANYOFL, which would warn about
         * the locale, though a property of one character above 255 does not
         * depend on it. */
        if (low == high && !resolved->locale && low >= NUM_ANYOF_CODE_POINTS)
            return false;
        op = select_regclass(set, utf8_only, dependency, flags, false,
                             invlist_len_(set) <= 2, low, high, &plan);
        if (op == END && low >= NUM_ANYOF_CODE_POINTS
            && !resolved->locale && !dependency && !flags)
        {
            op = select_high_regclass(pRExC_state, set, NULL, low,
                                      &plan.flags, &off);
            high_set = true;
        }
    }

    if (op == END)
        return false;
    if (off < 0) {
        off = REGNODE_ARG_LEN(op) ? reg1node(pRExC_state, op, plan.arg)
                                 : reg_node(pRExC_state, op);
        FLAGS(REGNODE_p(off)) = plan.flags;
        if (high_set)
            set_ANYOF_arg(pRExC_state, REGNODE_p(off), set, NULL, NULL, NULL);
        if (op == REG_ANY || op == SANY)
            MARK_NAUGHTY(1);
        if (op == POSIXL || op == NPOSIXL)
            RExC_contains_locale = true;
    }
    return true;
}

/* Emit a bracketed class or a property from its resolved form. With
 * 'specialize' the cheaper instructions are tried first. A /d class in a
 * pattern that has since been promoted to Unicode rules no longer
 * depends on the subject, so its UTF-8-only members are merged into
 * the main set before choosing. */
static void
S_nurex_emit_anyof(pTHX_ RExC_state_t *pRExC_state,
                   const resolved_regclass *resolved, bool specialize, bool can_fail)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_ANYOF;

    SV *set = SvREFCNT_inc(resolved->codepoints);
    SV *utf8_only = SvREFCNT_inc(resolved->utf8_only);
    U8 flags = resolved->flags;
    bool depends = resolved->depends;
    if (depends && pRExC_state->nurex->promote_unicode) {
        if (utf8_only) {
            invlist_union_(set, utf8_only, &set);
            SvREFCNT_dec_NN(utf8_only);
            utf8_only = NULL;
        }
        flags &= ~ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared;
        depends = false;
    }

    if (specialize && !resolved->locale_properties
        && nurex_emit_special_set(pRExC_state, resolved, set, utf8_only,
                                  flags, depends, can_fail))
    {
        SvREFCNT_dec(set);
        SvREFCNT_dec(utf8_only);
        return;
    }

    const U8 op = depends ? ANYOFD : resolved->posixl ? ANYOFPOSIXL
                                  : resolved->locale ? ANYOFL : ANYOF;
    const regnode_offset off =
        nurex_emit_node(pRExC_state, op, REGNODE_ARG_LEN(op));
    regnode *out = REGNODE_p(off);
    ANYOF_FLAGS(out) = flags;
    SV *names = resolved->runtime_defns;
    if (names && resolved->waiting && set) {
        SvREFCNT_dec_NN(set);
        set = invlist_clone(resolved->codepoints, NULL);
        names = defer_waiting_members(names, resolved->waiting, &set);
    }
    populate_regclass(pRExC_state, out, set, utf8_only, names,
                      SvREFCNT_inc(resolved->locale_only),
                      resolved->posixl, resolved->invert,
                      resolved->locale_properties);
    if (resolved->taken)
        keep_taken_letters(pRExC_state, out, resolved);
}

/* Each arm matches one subject character. Its continuation starts after
 * however many of the classes that character's fold takes. */
static nurex_fragment
S_nurex_emit_fold_class_run(pTHX_ RExC_state_t *pRExC_state,
                            const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_FOLD_CLASS_RUN;

    const nurex_fold_class_step *steps = NUREX_FOLD_CLASS_RUN(node).steps;
    const U32 count = NUREX_FOLD_CLASS_RUN(node).count;
    const struct nurex_tree *tree = pRExC_state->nurex;
    const bool depends = node->fold_charset == REGEX_DEPENDS_CHARSET
                      && !tree->utf8 && !tree->promote_unicode;
    struct fold_class_run_offsets {
        regnode_offset entry, test[3];
    } *offsets;
    Newxz(offsets, count + 1, struct fold_class_run_offsets);
    SAVEFREEPV(offsets);

    for (U32 i = 0; i < count; i++) {
        SV *classes[] = { steps[i].one, steps[i].two, steps[i].three };
        const bool branched = classes[1] || classes[2];
        regnode_offset previous = 0;
        offsets[i].entry = RExC_emit;
        for (int j = 2; j >= 0; j--) {
            if (!classes[j])
                continue;
            if (branched) {
                const regnode_offset branch = reg1node(pRExC_state, BRANCH, 0);
                BRANCH_CAPTURE_FLOOR_SET(REGNODE_p(branch), node->capture_floor);
                BRANCH_LAST_CAPTURE_SET(REGNODE_p(branch), node->capture_floor);
                if (previous)
                    nurex_link(pRExC_state, previous, branch);
                previous = branch;
            }
            offsets[i].test[j] = RExC_emit;
            if (!j) {
                nurex_emit_anyof(pRExC_state, &tree->classes[steps[i].base], true, true);
            }
            else {
                resolved_regclass gain = { .codepoints = classes[j] };
                if (depends) {
                    gain.codepoints = NULL;
                    invlist_subtract_(classes[j], PL_Latin1, &gain.codepoints);
                    SAVEFREESV(gain.codepoints);
                    invlist_intersection_(classes[j], PL_Latin1, &gain.utf8_only);
                    SAVEFREESV(gain.utf8_only);
                    gain.depends = true;
                }
                nurex_emit_anyof(pRExC_state, &gain, true, true);
            }
        }
        if (previous) {
            const regnode_offset end = reg_node(pRExC_state, TAIL);
            nurex_link(pRExC_state, previous, end);
        }
    }

    const regnode_offset end = reg_node(pRExC_state, TAIL);
    offsets[count].entry = end;
    for (U32 i = 0; i < count; i++) {
        for (U32 j = 0; j < 3; j++) {
            if (offsets[i].test[j])
                nurex_link(pRExC_state, offsets[i].test[j],
                           offsets[i + j + 1].entry);
        }
    }
    const nurex_fragment result = { offsets[0].entry, end };
    return result;
}

/* Pack adjacent exact leaves at emission time. The length field in
 * LEXACT is wide, but the link to the next instruction is still short.
 * Each chunk needs its own decision about requiring a UTF-8 subject. */
static nurex_fragment
S_nurex_emit_exact_run(pTHX_ RExC_state_t *pRExC_state, const U8 *text,
                        STRLEN bytes)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_EXACT_RUN;

    const STRLEN limit = MAX_LONG_STR_LEN;
    nurex_fragment run = { RExC_emit, 0 };
    while (bytes) {
        STRLEN len = MIN(bytes, limit);
        U8 op = len > U8_MAX ? LEXACT : EXACT;
        if (UTF) {
            if (len < bytes) {
                while (UTF8_IS_CONTINUATION(text[len]))
                    len--;
            }
            for (const U8 *p = text; p < text + len; p += UTF8SKIP(p)) {
                if (UTF8_IS_ABOVE_LATIN1_START(*p)) {
                    op = op == LEXACT ? LEXACT_REQ8 : EXACT_REQ8;
                    break;
                }
            }
        }
        const regnode_offset off = nurex_emit_node(pRExC_state, op,
                                            REGNODE_ARG_LEN(op) + STR_SZ(len));
        setSTR_LEN(REGNODE_p(off), len);
        Copy(text, STRING(REGNODE_p(off)), len, U8);
        if (run.last)
            nurex_link(pRExC_state, run.last, off);
        run.last = off;
        bytes -= len;
        text += len;
    }
    return run;
}

/* A jump trie owns its first literal. Its continuation can still contain
 * long runs, but the prefix must retain the length chosen by the planner. */
static nurex_fragment
S_nurex_emit_sequence(pTHX_ RExC_state_t *pRExC_state, U32 id,
                       nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_SEQUENCE;

    const struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node * const *nodes = tree->nodes;
    const U32 end = nodes[id]->after;
    /* The arm of a group that is itself a whole arm belongs to the
     * plan of the outer choice. See nurex_leaf_arm(). */
    U32 owner = nodes[id]->parent;
    while (owner > 1 && !tree->analysis[owner].alternatives
           && nodes[owner]->kind == NU_CHOICE && !nodes[owner]->quantified
           && nodes[owner]->parent == owner - 1
           && nodes[owner]->after == nodes[owner - 1]->after)
        owner = nodes[owner - 1]->parent;
    const U32 choice = tree->analysis[owner].alternatives;
    const bool jump = tree->analysis[id].partial_jump
                   || (choice && tree->choices[choice].method == NU_JUMP_TRIE);
    nurex_fragment body = { RExC_emit, 0 };
    for (U32 child = id + 1; child < end; ) {
        const nurex_node *node = nodes[child];
        U32 next = node->after;
        /* Width analysis has already checked the operand's diagnostics. */
        if (NUREX_DISCARD_ZERO_REPEAT(node)
            || (node->kind == NU_LITERAL && !NUREX_LITERAL(node).match_length
                && !node->quantified))
        {
            child = next;
            continue;
        }
        nurex_fragment fragment;
        if (node->kind == NU_LITERAL && node->op == EXACT && !node->quantified
            && NUREX_LITERAL(node).match_length && !(jump && child == id + 1))
        {
            STRLEN bytes = NUREX_LITERAL(node).match_length;
            while (next < end && nodes[next]->kind == NU_LITERAL
                   && nodes[next]->op == EXACT && !nodes[next]->quantified)
            {
                if (NUREX_LITERAL(nodes[next]).match_length) {
                    /* A splice can put unrelated slices of the literal
                     * pool side by side. Start a new run at a gap. */
                    if (NUREX_OFFSET(nodes[next]) != NUREX_OFFSET(node) + bytes)
                        break;
                    bytes += NUREX_LITERAL(nodes[next]).match_length;
                }
                next++;
            }
            if (bytes > NUREX_LITERAL(node).match_length)
                fragment = nurex_emit_exact_run(pRExC_state,
                               (const U8 *)tree->literals + NUREX_OFFSET(node), bytes);
            else
                fragment = nurex_emit(pRExC_state, child, layout);
        }
        else
            fragment = nurex_emit(pRExC_state, child, layout);
        if (body.last) {
            nurex_link(pRExC_state, body.last, fragment.first);
            /* The matcher reads the reserve from the next instruction.
             * Check both ends of the actual link before committing the
             * run. A different layout keeps ordinary greedy retries. */
            if (node->prev && node->prev->reserve_tail
                && !node->prev->auto_possessive)
            {
                regnode *run = REGNODE_p(body.last);
                const regnode *tail = REGNODE_p(fragment.first);
                if ((OP(run) == STAR || OP(run) == PLUS || OP(run) == CURLY)
                    && ((OP(tail) == PLUS && node->repeat_min == 1)
                        || (OP(tail) == CURLY
                            && (U32)CURLY_MIN_REPEAT(tail) == node->repeat_min)))
                    FLAGS(run) |= SIMPLE_LOOP_POSSESSIVE | SIMPLE_LOOP_RESERVE;
            }
            MARK_NAUGHTY(1);
        }
        body.last = fragment.last;
        child = next;
    }
    if (!body.last)
        body.last = reg_node(pRExC_state, NOTHING);
    return body;
}

/* The loop instruction for a repeated node. The analysis has the last
 * word where it planned one. Otherwise a test that the executor can
 * repeat one character at a time gets STAR, PLUS or CURLY, and
 * anything else gets the general CURLYX. */
static U8
S_nurex_repeat_opcode(const struct nurex_tree *tree, U32 id, U32 min, U32 max)
{
    PERL_ARGS_ASSERT_NUREX_REPEAT_OPCODE;

    /* Only the general loop can turn round inside a fold */
    if (NUREX_PENDING_FOLD(tree) && !tree->nodes[id]->pending_fold_apart)
        return CURLYX;
    const U16 planned = tree->analysis[id].repeat_op;
    if (planned)
        return (U8)planned;
    if (!nurex_simple_repeat(tree, tree->nodes[id]))
        return CURLYX;
    if (max == REG_INFTY && min <= 1)
        return min ? PLUS : STAR;
    return CURLY;
}

/* Two adjacent s characters can keep an otherwise ASCII word dependent
 * on the encoding of the subject under /d. */
static U8
S_nurex_literal_opcode(pTHX_ const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_LITERAL_OPCODE;

    const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(node);
    const U8 *end = text + NUREX_LITERAL(node).match_length;
    U8 op = (U8)node->op;
    if (op == EXACTF && tree->pending_fold_bytes)
        return EXACTF;
    if (NUREX_PENDING_FOLD(tree) && !node->pending_fold_apart)
        return op == EXACTF && nurex_ascii_fold(tree, node) ? EXACTFU : op;
    if (op == EXACTFU_S_EDGE)    /* only study_chunk may consume this */
        croak("panic: regex literal still marked EXACTFU_S_EDGE");
    if (op == EXACTF && nurex_ascii_fold(tree, node))
        op = EXACTFU;
    if (tree->utf8 && (IS_EXACT_OR_NF(op) || op == EXACTFU)) {
        for (const U8 *p = text; p < end; p += UTF8SKIP(p)) {
            if (!UTF8_IS_ABOVE_LATIN1_START(*p))
                continue;
            if (op != EXACTFU)
                return op == EXACT ? EXACT_REQ8 : EXACT_NF_REQ8;
            /* The Latin-1 micro sign folds to Greek small mu. */
            if (utf8_to_uv_or_die(p, end, NULL) != GREEK_SMALL_LETTER_MU)
                return EXACTFU_REQ8;
        }
    }

    if (NUREX_LITERAL(node).match_length != 1 || !isALPHA_A(*text)
        || !(op == EXACTFAA
             || (op == EXACTFS
                 && node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET)
             || ((op == EXACTFU
                  || (op == EXACTFS && node->fold_charset != REGEX_LOCALE_CHARSET))
                 && !HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(*text))))
        return op;

    /* Leave a branch prefix intact for the trie builder. A word trie
     * takes its words from plain groups nested in an arm as well, as in
     * a|(?:b), so look out through those for the choice. */
    nurex_node * const *nodes = tree->nodes;
    U32 arm = node->parent;
    for (;;) {
        const U32 group = nodes[arm]->parent;
        if (nodes[group + 1]->after != nodes[group]->after) {
            const U32 choice = tree->analysis[group].alternatives;
            /* A partial trie needs only the word at the start of an arm.
             * Any other letter in a choice that stays as branches
             * is free to use the mask. */
            if (choice && tree->choices[choice].method == NU_BRANCHES
                && (nodes[arm + 1] != node || !nurex_partial_trie_type(tree, arm)))
                return ANYOFM;
            return op;
        }
        const U32 outer = nodes[group]->parent;
        if (!group || nodes[group]->kind != NU_CHOICE || nodes[group]->quantified
            || outer + 1 != group || nodes[group]->after != nodes[outer]->after)
            return ANYOFM;
        arm = outer;
    }
}

/* Emit the instructions for one node, leaving its quantifier to the
 * caller. 'looped' says that a loop instruction has just been written
 * for it, which changes two things: a group whose loop records the
 * captures itself is entered through NOTHING in place of OPEN, and a
 * class may not turn into OPFAIL, since the simple loops only repeat
 * something that consumes a character. */
static nurex_fragment
S_nurex_emit_atom(pTHX_ RExC_state_t *pRExC_state, U32 id,
                  nurex_layout *layout, bool looped)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_ATOM;

    const struct nurex_tree *tree = pRExC_state->nurex;
    const nurex_node *node = tree->nodes[id];
    const nurex_node_analysis *analysis = &tree->analysis[id];
    nurex_fragment body = { RExC_emit, RExC_emit };

    switch (node->kind) {
        case NU_SEQUENCE:
            body = nurex_emit_sequence(pRExC_state, id, layout);
            break;
        case NU_CAPTURE:
        case NU_RESET:
        case NU_CHOICE:
            if (looped && analysis->repeat_op
                && node->last_capture > node->capture_floor)
            {
                /* Both opcodes expect a node in place of OPEN and use its
                 * link to find the body. The repeat itself records captures. */
                const regnode_offset entry = reg_node(pRExC_state, NOTHING);
                /* A wrapper around a single capture has one sequence
                 * inside that capture, with no branches to emit. */
                body = node->kind == NU_CAPTURE
                     ? nurex_emit_group(pRExC_state, id, layout)
                     : nurex_emit(pRExC_state, id + 3, layout);
                nurex_link(pRExC_state, entry, body.first);
                break;
            }
            body = nurex_emit_group(pRExC_state, id, layout);
            break;
        case NU_CONDITIONAL:
            body = nurex_emit_conditional(pRExC_state, id, layout);
            break;
        case NU_ASSERTION:
        case NU_ATOMIC:
            body = nurex_emit_subpattern(pRExC_state, id, layout);
            break;
        case NU_SCRIPT_RUN:
            body = nurex_emit_script_run(pRExC_state, id, layout);
            break;
        case NU_LITERAL: {
            if (!NUREX_LITERAL(node).match_length) {
                reg_node(pRExC_state, NOTHING);
                break;
            }
            const U8 op = nurex_literal_opcode(tree, node);
            if (op == ANYOFM) {
                const U8 mask = (U8)~('A' ^ 'a');
                reg1node(pRExC_state, ANYOFM, 0);
                ANYOFM_MATCH_VALUE_SET(REGNODE_p(body.first),
                                        tree->literals[NUREX_OFFSET(node)] & mask);
                ANYOFM_MASK_SET(REGNODE_p(body.first), mask);
                break;
            }
            const U32 bytes = NUREX_LITERAL(node).match_length;
            const U8 long_op = bytes > U8_MAX && op != EXACTFS ? LEXACTF : op;
            assert(bytes <= U8_MAX || op == EXACTFS || isEXACTFish(op));
            nurex_emit_node(pRExC_state, long_op,
                            REGNODE_ARG_LEN(long_op) + STR_SZ(bytes));
            if (long_op == LEXACTF)
                FLAGS(REGNODE_p(body.first)) = op;
            else if (op == EXACTFS)
                EXACTFS_CHARSET_SET(REGNODE_p(body.first), node->fold_charset);
            setSTR_LEN(REGNODE_p(body.first), bytes);
            Copy(tree->literals + NUREX_OFFSET(node), STRING(REGNODE_p(body.first)),
                 bytes, char);
            break;
        }
        case NU_SET: {
            const resolved_regclass *resolved = &tree->classes[NUREX_SET_ID(node)];
            /* regrepeat() only accepts consuming atoms, including for a
             * single class inside a capture handled by CURLYN. */
            const U32 group = tree->nodes[node->parent]->parent;
            const bool can_fail = !looped
                               && tree->analysis[group].repeat_op != CURLYN;
            nurex_emit_anyof(pRExC_state, resolved, true, can_fail);
            break;
        }
        case NU_FOLD_CLASS_RUN:
            body = S_nurex_emit_fold_class_run(aTHX_ pRExC_state, node);
            break;
        case NU_WIDE_SEQUENCE:
            S_emit_wide_sequence(aTHX_ pRExC_state,
                                 NUREX_WIDE_SEQUENCE(node).text,
                                 NUREX_WIDE_SEQUENCE(node).flags);
            break;
        case NU_CODEPOINT: {
            if (node->op == FOLDCHAR) {
                const regnode_offset point = reg1node(pRExC_state, FOLDCHAR,
                                                       NUREX_TEXT(node).codepoint);
                FOLDCHAR_AA_SET(REGNODE_p(point),
                               node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET);
                break;
            }
            SV *set = add_cp_to_invlist(NULL, NUREX_TEXT(node).codepoint);
            SAVEFREESV(set);
            const resolved_regclass resolved = {
                .codepoints = set, .locale = node->op == ANYOFL
            };
            nurex_emit_anyof(pRExC_state, &resolved, false, false);
            break;
        }
        case NU_LINEBREAK:
        case NU_GRAPHEME:
            reg_node(pRExC_state, node->kind == NU_LINEBREAK ? LNBREAK : CLUMP);
            MARK_NAUGHTY(1);
            break;
        case NU_CLASS:
            reg_node(pRExC_state, node->op);
            MARK_NAUGHTY(1);
            break;
        case NU_POSIX:
            reg_node(pRExC_state, node->op);
            POSIX_CLASS_SET(REGNODE_p(body.first), NUREX_POSIX_ID(node));
            MARK_NAUGHTY(1);
            break;
        case NU_ANCHOR:
            reg_node(pRExC_state, node->op);
            if (node->op == SBOL)
                SBOL_IS_ABSOLUTE_SET(REGNODE_p(body.first), NUREX_ABSOLUTE_START(node));
            break;
        case NU_BOUNDARY:
            if (NUREX_BOUNDARY(node) == NU_FOLD_BREAK) {
                assert(NUREX_PENDING_FOLD(tree));
                reg_node(pRExC_state, TAIL);
                FOLD_BREAK_SET(REGNODE_p(body.first));
                break;
            }
            reg_node(pRExC_state, node->op);
            BOUNDARY_TYPE_SET(REGNODE_p(body.first), NUREX_BOUNDARY(node));
            break;
        case NU_VERB:
            nurex_emit_verb(pRExC_state, node);
            break;
        case NU_BACKREF: {
            const regnode_offset ref =
                reg1node(pRExC_state, (U8)node->op,
                         nurex_capture_operand(pRExC_state, node));
            if (node->simple_backref)
                REF_FOLDS_SIMPLY_SET(REGNODE_p(ref), TRUE);
            RExC_sawback = true;
            break;
        }
        case NU_EVAL: {
            const U32 slot = S_reg_add_eval_data(aTHX_ pRExC_state, NUREX_EVAL_ID(node));
            const bool dynamic = NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL;
            if (dynamic) {
                reg_node(pRExC_state, LOGICAL);
                LOGICAL_MODE_SET(REGNODE_p(body.first), 2);
            }
            body.last = reg2node(pRExC_state, EVAL, slot, NUREX_EVAL(node).flags);
            EVAL_IS_OPTIMISTIC_SET(REGNODE_p(body.last),
                                   NUREX_EVAL(node).optimistic);
            if (dynamic) {
                EVAL_CLEARS_CAPTURES_SET(REGNODE_p(body.last),
                                         node->clear_captures);
                EVAL_IN_FOLD_CLASSES_SET(REGNODE_p(body.last),
                                         NUREX_EVAL(node).fold_classes);
                nurex_link(pRExC_state, body.first, body.last);
            }
            break;
        }
        case NU_CALL:
            layout->calls[id] = reg2node(pRExC_state, GOSUB, NUREX_REF(node).target, 0);
            break;
        default:
            NOT_REACHED;
    }
    if (node->kind != NU_SEQUENCE && node->kind != NU_CAPTURE
        && node->kind != NU_RESET && node->kind != NU_CHOICE)
    {
        NUREX_SOURCE_SPAN(body.first, node);
        if (body.last != body.first)
            NUREX_SOURCE_SPAN(body.last, node);
    }
    return body;
}

/* Write the loop instruction that comes before a repeated body, with
 * MINMOD in front of it for a lazy loop, and return its offset. A
 * general loop whose body is too long for a short link also gets a
 * LONGJMP to leave by, returned in *long_exit. */
static regnode_offset
S_nurex_emit_loop_head(pTHX_ RExC_state_t *pRExC_state, U32 id, U8 repeat_op,
                       U32 min, U32 max, bool flag_loop,
                       regnode_offset *long_exit)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_LOOP_HEAD;

    const struct nurex_tree *tree = pRExC_state->nurex;
    const nurex_node *node = tree->nodes[id];
    const nurex_node_analysis *analysis = &tree->analysis[id];
    const regnode_offset start = RExC_emit;
    const bool lazy = node->quantifier_mode == NU_LAZY;

    if (lazy)
        reg_node(pRExC_state, MINMOD);
    const regnode_offset repeat =
        nurex_emit_node(pRExC_state, repeat_op, REGNODE_ARG_LEN(repeat_op));
    if (lazy)
        nurex_link(pRExC_state, start, repeat);
    if (repeat_op != STAR && repeat_op != PLUS)
        S_init_curly(REGNODE_p(repeat), min, max,
                     node->capture_floor, node->last_capture);
    if (flag_loop && repeat_op != CURLYN) {
        FLAGS(REGNODE_p(repeat)) = SIMPLE_LOOP_POSSESSIVE;
        if (repeat_op == STAR && tree->search.skip_run == id)
            FLAGS(REGNODE_p(repeat)) |= SIMPLE_LOOP_SKIP_RUN;
    }
    else if (node->local_possessive && !RExC_contains_locale
             && (repeat_op == PLUS || repeat_op == CURLY))
        FLAGS(REGNODE_p(repeat)) = SIMPLE_LOOP_LOCAL_POSSESSIVE;
    if (!flag_loop && nurex_is_late_set(tree, node)
        && (repeat_op == STAR || repeat_op == PLUS || repeat_op == CURLY))
        FLAGS(REGNODE_p(repeat)) |= SIMPLE_LOOP_LATE;
    if (repeat_op == CURLYX) {
        CURLYX_CAPTURE_FLOOR_SET(REGNODE_p(repeat), node->capture_floor);
        if (nurex_needs_long_link(tree->nodes, id)) {
            /* CURLYX follows its short link to LONGJMP for the exit.
             * On entry, NOTHING steps over that link into the body. */
            const regnode_offset entry = reg_node(pRExC_state, NOTHING);
            *long_exit = reg1node(pRExC_state, LONGJMP, 0);
            nurex_link(pRExC_state, repeat, *long_exit);
            REGNODE_STEP_OVER(entry,tregnode_NOTHING,tregnode_LONGJMP);
        }
    }
    else if (analysis->repeat_op && node->last_capture > node->capture_floor) {
        CURLY_CAPTURE_PARENS_SET(REGNODE_p(repeat), node->last_capture);
    }
    if (repeat_op == CURLYN || repeat_op == CURLYM)
        CURLYNM_FLAGS_SET(REGNODE_p(repeat), analysis->repeat_flags
                            | (flag_loop ? CURLYN_POSSESSIVE : 0));
    if (max == REG_INFTY)
        RExC_seen |= REG_UNBOUNDED_QUANTIFIER_SEEN;
    return repeat;
}

/* True for an instruction that tests one character and that
 * regrepeat() in regexec.c can run. Locale forms are left out. */
static bool
S_nurex_one_character_op(const regnode *node)
{
    PERL_ARGS_ASSERT_NUREX_ONE_CHARACTER_OP;

    switch (OP(node)) {
    case REG_ANY: case SANY:
    case ANYOF: case ANYOFD: case ANYOFM: case NANYOFM: case NEXACTb:
    case ANYOFH: case ANYOFHb: case ANYOFHbbm: case ANYOFHr: case ANYOFHs:
    case ANYOFR: case ANYOFRb:
    case POSIXD: case POSIXU: case POSIXA:
    case NPOSIXD: case NPOSIXU: case NPOSIXA:
        return true;
    default:
        return false;
    }
}

/* Walk one arm of a loop body as S_simple_steps() in regexec.c will,
 * from 'node' to the SUCCEED or WHILEM that ends it, and say whether
 * the engine can run all of it there. This reads the instructions
 * rather than the tree because the emitter may have written an arm
 * another way, as a trie for one. *least counts the characters the
 * arm has to take. The two functions must accept the same programs. */
static bool
S_nurex_simple_steps(pTHX_ const regnode *node, const bool inner, bool *same_utf8,
                     U32 *least)
{
    PERL_ARGS_ASSERT_NUREX_SIMPLE_STEPS;

    while (node) {
        switch (OP(node)) {
        case SUCCEED:
        case WHILEM:
            return true;
        case TAIL:
        case NOTHING:
            break;
        case IFMATCH:
        case UNLESSM: {
            /* A lookahead, not one inside another. */
            U32 ignored = 0;
            if (FLAGS(node) || inner
                || !nurex_simple_steps(REGNODE_AFTER(node), true, same_utf8,
                                         &ignored))
                return false;
            break;
        }
        case STAR:
        case PLUS:
            if (FLAGS(node) != SIMPLE_LOOP_POSSESSIVE
                || !(nurex_one_character_op(REGNODE_AFTER(node))
                     || OP(REGNODE_AFTER(node)) == EXACT))
                return false;
            *least += OP(node) == PLUS;
            break;
        case CURLY:
            if (!(FLAGS(node) == SIMPLE_LOOP_POSSESSIVE
                  || (!(FLAGS(node) & ~SIMPLE_LOOP_LATE)
                      && CURLY_MIN_REPEAT(node) == CURLY_MAX_REPEAT(node)))
                || !(nurex_one_character_op(REGNODE_AFTER(node))
                     || OP(REGNODE_AFTER(node)) == EXACT))
                return false;
            *least += CURLY_MIN_REPEAT(node);
            break;
        case EXACT: {
            const U8 *s = (const U8 *)STRING(node);
            const U8 * const end = s + STR_LEN(node);
            if (s == end)
                return false;
            while (s < end && UTF8_IS_INVARIANT(*s))
                s++;
            if (s < end)
                *same_utf8 = true;
            *least += 1;
            break;
        }
        default:
            if (!nurex_one_character_op(node))
                return false;
            *least += 1;
            break;
        }
        node = regnext((regnode *)node);
    }
    return false;
}

/* The flags for a loop that never gives an iteration back, or zero if
 * its body is not one the engine's helper can run. Every arm has to
 * take a character, so that no iteration is empty. */
static U8
S_nurex_group_loop_flags(pTHX_ const regnode *body)
{
    PERL_ARGS_ASSERT_NUREX_GROUP_LOOP_FLAGS;

    bool same_utf8 = false;

    if (OP(body) != BRANCH) {
        U32 least = 0;
        if (!nurex_simple_steps(body, false, &same_utf8, &least) || !least)
            return 0;
    }
    else {
        const regnode *arm = body;
        for (; arm && OP(arm) == BRANCH; arm = regnext((regnode *)arm)) {
            U32 least = 0;
            if (!nurex_simple_steps(REGNODE_AFTER(arm), false, &same_utf8,
                                      &least)
                || !least)
                return 0;
        }
        if (!arm || OP(arm) != TAIL)
            return 0;
    }
    return GROUP_LOOP_KEEPS | (same_utf8 ? GROUP_LOOP_SAME_UTF8 : 0);
}

/* Finish a loop once its body has been written, and return the node
 * the caller links to whatever follows. The loops over one character
 * need nothing more. CURLYM ends its body with SUCCEED. The general
 * loop ends it with WHILEM and leaves through a NOTHING. */
static regnode_offset
S_nurex_emit_loop_tail(pTHX_ RExC_state_t *pRExC_state, U32 id,
                       nurex_layout *layout, U8 repeat_op, U32 max,
                       regnode_offset repeat, regnode_offset long_exit,
                       regnode_offset body_last)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_LOOP_TAIL;

    const struct nurex_tree *tree = pRExC_state->nurex;
    const nurex_node *node = tree->nodes[id];

    if (repeat_op == STAR || repeat_op == PLUS) {
        MARK_NAUGHTY(repeat_op == STAR ? 4 : 3);
        return repeat;
    }
    if (repeat_op == CURLY || repeat_op == CURLYN) {
        MARK_NAUGHTY_EXP(2, 2);
        return repeat;
    }
    /* A loop the tree proved never gives an iteration back. Whether
     * the engine can run its body in one call is read from the body
     * as written. A general loop too long for a short link is left
     * out. */
    const bool keeps = node->keeps_turns && node->kind == NU_CHOICE
                    && node->quantifier_mode != NU_LAZY;

    if (repeat_op == CURLYM) {
        const regnode_offset done = reg_node(pRExC_state, SUCCEED);
        nurex_link(pRExC_state, body_last, done);
        if (keeps && !CURLY_CAPTURE_PARENS(REGNODE_p(repeat))) {
            const U8 flags = nurex_group_loop_flags(
                                 REGNODE_AFTER(REGNODE_p(repeat)));
            if (flags)
                FLAGS(REGNODE_p(repeat)) = flags
                    | (node->keeps_at_end ? GROUP_LOOP_AT_END : 0);
        }
        MARK_NAUGHTY_EXP(1, 4);
        return repeat;
    }

    const regnode_offset loop = reg_node(pRExC_state, WHILEM);
    const regnode_offset exit = reg_node(pRExC_state, NOTHING);
    U8 slot = 0;
    if (max == REG_INFTY
        && RExC_rxi->slc_whilem_seen < SLC_MAX_WHILEM_NODES
        && nurex_cacheable_loop(tree, layout, id))
        slot = ++RExC_rxi->slc_whilem_seen;
    FLAGS(REGNODE_p(loop)) = node->clear_captures
                           ? WHILEM_CLEAR_CAPTURE_MODE : 0;
    WHILEM_CACHE_SLOT_SET(REGNODE_p(loop), slot);
    nurex_link(pRExC_state, body_last, loop);
    if (long_exit)
        nurex_link(pRExC_state, long_exit, exit);
    else
        nurex_link(pRExC_state, repeat, exit);
    if (keeps && !long_exit && !node->clear_captures) {
        const U8 flags = nurex_group_loop_flags(
                             REGNODE_AFTER(REGNODE_p(repeat)));
        if (flags)
            FLAGS(REGNODE_p(repeat)) = flags
                | (node->keeps_at_end ? GROUP_LOOP_AT_END : 0);
    }
    MARK_NAUGHTY_EXP(1, 4);
    return exit;
}

/* Emit one node with its quantifier. This is the function every other
 * emitter calls for a child.
 *
 * The node's own instructions are the body. Around it go, from the
 * inside out: the loop, when the node repeats; and SUSPEND ... SUCCEED,
 * when a possessive repeat is not a single-character loop that can
 * carry the possessive flag itself.
 *
 * The loop instruction comes first in the program, so it is written
 * before the body and completed after it. STAR, PLUS, CURLY and CURLYN
 * repeat one character and need nothing after the body. CURLYM repeats
 * a body of fixed width that ends in SUCCEED. Everything else is the
 * general loop: CURLYX, the body, WHILEM, and a NOTHING to exit to. */
static nurex_fragment
S_nurex_emit(pTHX_ RExC_state_t *pRExC_state, U32 id,
             nurex_layout *layout)
{
    PERL_ARGS_ASSERT_NUREX_EMIT;

    const struct nurex_tree *tree = pRExC_state->nurex;
    const nurex_node *node = tree->nodes[id];
    const nurex_node_analysis *analysis = &tree->analysis[id];
    const bool impossible = node->repeat_max < node->repeat_min;
    U32 min = node->repeat_min;
    U32 max = node->repeat_max;
    if (analysis->empty_body && !node->postponed && !node->not_a_test
        && !impossible)
    {
        /* Testing a position again gives the same answer, so (?=a){3} can
         * be (?=a). A body that can tell its iterations apart keeps its
         * count, and so does a call or a (??{...}).
         *
         * In clear capture mode an iteration beyond the minimum is tried
         * and then rejected. That backtracks into a verb in the body, which
         * can end the search, so one such iteration has to stay. */
        const bool rejects_verb = node->clear_captures && node->repeats_verb
                                                       && min && max > min;
        min = MIN(min, 1);
        max = rejects_verb ? 2 : MIN(max, 1);
    }
    /* Even {1} clears a capture inherited from an enclosing loop. */
    const bool repeated = min != 1 || max != 1
                       || (node->clear_captures && node->quantified
                           && node->last_capture > node->capture_floor);
    const U8 repeat_op = repeated
                       ? nurex_repeat_opcode(tree, id, min, max) : 0;
    const bool possessive = (node->quantifier_mode == NU_POSSESSIVE
                             || node->auto_possessive)
                         && !(NUREX_PENDING_FOLD(tree) && !min && !max);
    /* A greedy loop over one character can be told to keep what it
     * takes, which costs less than an atomic group around it. */
    const bool flag_loop = possessive && repeated && !impossible
                        && node->quantifier_mode != NU_LAZY
                        && (repeat_op == STAR || repeat_op == PLUS
                            || repeat_op == CURLY || repeat_op == CURLYN);
    const regnode_offset atomic = possessive && !flag_loop
                                ? reg2node(pRExC_state, SUSPEND, 0, 0) : 0;
    const regnode_offset start = RExC_emit;
    regnode_offset repeat = 0, long_exit = 0;
    if (impossible) {
        reg1node(pRExC_state, OPFAIL, 0);
    }
    else if (repeated) {
        repeat = nurex_emit_loop_head(pRExC_state, id, repeat_op, min, max,
                                      flag_loop, &long_exit);
        /* GOSUB enters CURLYN itself, past any MINMOD or SUSPEND.
         * The matcher then tests the body once without recapturing. */
        if (repeat_op == CURLYN && layout->entries)
            layout->entries[NUREX_CAPTURE_ID(node)] = repeat;
    }
    /* A written bracket takes whole characters even when the parser
     * turned it into text. Each iteration has its own two edges. The loops
     * over one character count whole characters anyway. */
    const regnode_offset bracket = NUREX_PENDING_FOLD_BRACKET(tree, node)
                                && repeat_op != STAR && repeat_op != PLUS
                                && repeat_op != CURLY
                                 ? reg_node(pRExC_state, TAIL) : 0;
    nurex_fragment body = nurex_emit_atom(pRExC_state, id, layout,
                                         repeat != 0);
    if (bracket) {
        const regnode_offset end = reg_node(pRExC_state, TAIL);
        FOLD_BREAK_SET(REGNODE_p(bracket));
        FOLD_BREAK_SET(REGNODE_p(end));
        nurex_link(pRExC_state, bracket, body.first);
        nurex_link(pRExC_state, body.last, end);
        body.first = bracket;
        body.last = end;
    }

    /* Record the class itself before a repeat replaces its entry point.
     * The program can still move, so keep an offset until installation. */
    if (id && !analysis->alternatives && id == tree->search.start_class) {
        const U8 op = OP(REGNODE_p(body.first));
        if (op != SANY && op != REG_ANY && op != OPFAIL)
            layout->start_class = body.first;
    }

    /* Reuse the emitted test. Larger programs and classes needing
     * runtime resolution simply keep the ordinary search. */
    if (id && id == tree->search.end_class && body.first <= REG_ENDCLASS_OFFSET) {
        const regnode * const test = REGNODE_p(body.first);
        const U8 op = OP(test);
        if (op == ANYOFR || op == ANYOFM || op == POSIXA
            || (op == ANYOF && !ANYOF_FLAGS(test)
                && ANYOF_MATCHES_NONE_OUTSIDE_BITMAP(test)))
        {
            RExC_rxi->regendclass = (U16)body.first;
            if (tree->nodes[id + 1]->op == SEOL)
                RExC_rxi->regendclass |= REG_ENDCLASS_SEOL;
        }
    }

    /* The tail floor steps back over this run one character at a
     * time, so it needs a test of a single character whose answer
     * does not depend on the locale. */
    if (id && id == tree->search.tail_class && body.first <= U16_MAX) {
        const U8 op = OP(REGNODE_p(body.first));
        bool usable = REGNODE_SIMPLE(op) && REGNODE_TYPE(op) != EXACT
                      && op != POSIXL && op != NPOSIXL
                      && op != ANYOFL && op != ANYOFPOSIXL;
        if (node->kind == NU_LITERAL)
            usable = op == EXACT || op == EXACT_REQ8;

        /* A class that warns when it meets a code point above Unicode
         * does so at each test, and starting at the floor would skip
         * the attempts that make some of them. */
        if (op == ANYOF
            && (ANYOF_FLAGS(REGNODE_p(body.first)) & ANYOF_WARN_SUPER__shared))
            usable = false;
        if (usable)
            RExC_rxi->regtail_class = (U16)body.first;
    }

    /* A position of the tail row tests one character with the class
     * emitted here, under the same conditions as the single run above.
     * A position left without a test cancels the row at installation. */
    if (id && tree->search.tail_row && body.first <= U32_MAX) {
        struct reg_tail_row * const row = tree->search.tail_row;
        const U8 op = OP(REGNODE_p(body.first));
        bool usable = REGNODE_SIMPLE(op) && REGNODE_TYPE(op) != EXACT && op != EXACTFS
                      && op != POSIXL && op != NPOSIXL
                      && op != ANYOFL && op != ANYOFPOSIXL;

        /* A class that warns when it meets a code point above Unicode
         * does so at each test, and the floor would move or drop
         * those. */
        if (op == ANYOF
            && (ANYOF_FLAGS(REGNODE_p(body.first)) & ANYOF_WARN_SUPER__shared))
            usable = false;

        for (U8 i = 0; i < row->count; i++) {
            if (tree->search.tail_row_nodes[i] == id)
                row->item[i].test = usable ? (U32)body.first : 0;
        }
    }

    if (impossible) {
        nurex_link(pRExC_state, start, body.first);
        body.first = start;
        NUREX_SOURCE_SPAN(start, node);
    }
    else if (repeat) {
        body.first = start;
        body.last = nurex_emit_loop_tail(pRExC_state, id, layout, repeat_op,
                                         max, repeat, long_exit, body.last);
        NUREX_RECORD_SPAN(start, node, true);
        if (repeat != start)
            NUREX_RECORD_SPAN(repeat, node, true);
    }
    if (atomic) {
        nurex_subpattern_captures(pRExC_state, atomic, node);
        const regnode_offset end = reg_node(pRExC_state, SUCCEED);
        nurex_link(pRExC_state, body.last, end);
        NUREX_RECORD_SPAN(atomic, node, true);
        const nurex_fragment result = { atomic, atomic };
        NUREX_AST_EMIT(tree, node, atomic);
        return result;
    }
    NUREX_AST_EMIT(tree, node, start);
    return body;
}

/* Allocate layout tables once and patch forward calls after emission. */
static void
S_nurex_emit_program(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_EMIT_PROGRAM;

    struct nurex_tree *tree = pRExC_state->nurex;
    assert(tree->index_current);
    const bool has_calls = cBOOL(RExC_seen & REG_RECURSE_SEEN);
    const Size_t count = has_calls ? 2 * (Size_t)tree->count + RExC_npar
                                   : tree->count;
    regnode_offset *offsets;
    Newxz(offsets, count, regnode_offset);
    SAVEFREEPV(offsets);
    /* The parse estimated the program from the length of the pattern.
     * The tree gives a closer figure, and one resize here saves
     * several small ones on the way. */
    const Size_t estimate = 2 * (Size_t)tree->count + 8;
    if (RExC_capacity < estimate)
        S_resize_regprog(aTHX_ pRExC_state, estimate);
    nurex_layout layout = {
        .arm_tails = offsets,
        .calls = has_calls ? offsets + tree->count : NULL,
        .entries = has_calls ? offsets + 2 * (Size_t)tree->count : NULL,
        .cache_bars = nurex_find_cache_bars(tree)
    };
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (tree->source_parts) {
        const U32 source[] = { tree->source_utf8, tree->nodes[0]->end };
        layout.source_map = sv_2mortal(newSVpvn((const char *)source, sizeof(source)));
        layout.rewrite_map = newSVpvs_flags("", SVs_TEMP);
        layout.pretty_map = newSVpvs_flags("", SVs_TEMP);
    }
#endif
    if (tree->choices && !NUREX_PENDING_FOLD(tree))
        nurex_plan_partial_tries(pRExC_state);
    const nurex_fragment program = nurex_emit(pRExC_state, 0, &layout);
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (layout.source_map) {
        const U32 slot = reg_add_data(pRExC_state, STR_WITH_LEN("mMSSS"));
        RExC_rxi->data->data[slot] = REG_KEEP_SV(layout.source_map);
        RExC_rxi->data->data[slot + 1] = REG_KEEP_SV(layout.rewrite_map);
        RExC_rxi->data->data[slot + 2] = REG_KEEP_SV(tree->rewrite_text);
        RExC_rxi->data->data[slot + 3] = REG_KEEP_SV(layout.pretty_map);
        RExC_rxi->data->data[slot + 4] = REG_KEEP_SV(tree->pretty_text);
    }
#endif
    tree->start_class_offset = layout.start_class;
    if (has_calls) {
        layout.entries[0] = program.first;
        /* Forward definitions and the final regnode buffer are now available. */
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            if (node->kind == NU_CALL && layout.calls[id]) {
                if (NUREX_REF(node).target >= (U32)RExC_npar)
                    FAIL("panic: regex call target out of range");
                const regnode_offset call = layout.calls[id];
                const regnode_offset target = layout.entries[NUREX_REF(node).target];
                const I32 offset = nurex_checked_jump(pRExC_state, call,
                                                      target, I32_MIN, I32_MAX);
                GOSUB_TARGET_OFFSET_SET(REGNODE_p(call), offset);
                if (tree->search.call_tests)
                    GOSUB_TEST_SET(REGNODE_p(call),
                                   tree->search.call_slots[NUREX_REF(node).target]);
            }
        }
        if (tree->search.call_tests) {
            const Size_t size = REG_CALL_TESTS_SIZE(tree->search.call_tests->count);
            Newxc(RExC_rxi->call_tests, size, char, struct reg_call_tests);
            Copy(tree->search.call_tests, RExC_rxi->call_tests, size, char);
        }
    }
    RExC_end_op = REGNODE_p(program.last);
}

/* The usual test estimates how often the filter rejects a character.
 * It cannot see the cost of a failed attempt. In a?b?c?...\w each
 * rejected start saves a trip through every optional atom. */
static bool
S_nurex_costly_start(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_COSTLY_START;

    const struct nurex_tree *tree = pRExC_state->nurex;
    enum { NUREX_OPTIONAL_PREFIX = 32 };

    /* A qrstr fragment has a flag group around it. Descend through
     * required groups as long as there is only one arm to enter. */
    if (RExC_contains_locale || tree->count < 2 + NUREX_OPTIONAL_PREFIX
        || tree->nodes[1]->after != tree->count)
        return false;
    U32 first = 2;
    for (;;) {
        const nurex_node *group = tree->nodes[first];
        if (group->kind != NU_CHOICE && group->kind != NU_CAPTURE)
            break;
        if (!group->repeat_min || group->after - first < 2 + NUREX_OPTIONAL_PREFIX
            || tree->nodes[first + 1]->after != group->after)
            return false;
        first += 2;
    }

    /* Keep a broad filter only if it can reject some byte. In an
     * inversion list starting at zero the second boundary is the
     * first excluded character. A lone zero covers everything. */
    SV *chars = tree->search.initial_chars;
    const UV len = invlist_len_(chars);
    if (!len)
        return false;
    const UV *ranges = invlist_array(chars);
    if (!ranges[0] && (len == 1 || ranges[1] >= 256))
        return false;

    for (U32 i = first; i < first + NUREX_OPTIONAL_PREFIX; i++) {
        const nurex_node *node = tree->nodes[i];
        if (node->repeat_min || !node->repeat_max
            || (node->kind != NU_LITERAL && node->kind != NU_SET
                && node->kind != NU_POSIX))
            return false;
    }
    return true;
}

/* Copy the search plan into the regexp. Only this step translates the
 * plan into what regexec.c reads: the anchored and floating substrings
 * with their offsets, the start class, the anchor flags and the
 * minimum length, which it returns. The tree and its analysis tables
 * die with the compiler.
 *
 * lengths[] holds the length of each check that was installed, or -1.
 * Zero is a real length: an empty word with a tail check. The executor
 * searches for the floating check unless the fixed one is longer. */
static SSize_t
S_nurex_install_search(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_INSTALL_SEARCH;

    const struct nurex_tree *tree = pRExC_state->nurex;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    nurex_search_maps maps = { 0 };
    if (tree->source_parts) {
        const struct reg_data *data = RExC_rxi->data;
        for (U32 i = 1; i < data->count; i++) {
            if (data->what[i] != 'm')
                continue;
            maps.source = MUTABLE_SV(data->data[i]);
            maps.compact = MUTABLE_SV(data->data[i+1]);
            maps.pretty = MUTABLE_SV(data->data[i+3]);
            break;
        }
    }
#endif
    SSize_t minlen = tree->width.min;
    RExC_maxlen = tree->width.max;
    if (NUREX_PENDING_FOLD(tree))
        RExC_rx->intflags |= PREGf_PENDING_FOLD;
    if (tree->pending_fold_bytes)
        RExC_rx->intflags |= PREGf_PENDING_FOLD_BYTES;
    if (tree->pending_fold_aa)
        RExC_rx->intflags |= PREGf_PENDING_FOLD_AA;
    /* Zero is a valid tail check. */
    SSize_t lengths[NU_CHECK_SLOTS] = { -1, -1 };
    RExC_rx->intflags |= tree->search.anchors;
    RExC_rx->gofs = tree->search.gofs;
    RExC_rxi->byte_gofs = tree->search.byte_gofs;
    /* Without its class the floor would be wrong, not merely absent.
     * The same goes for a row with a position that has no test. */
    bool tail_usable = tree->search.tail_flags
                    && (!tree->search.tail_class || RExC_rxi->regtail_class);
    if (tail_usable && tree->search.tail_row) {
        const struct reg_tail_row * const row = tree->search.tail_row;
        for (U8 i = 0; i < row->count; i++) {
            if (tree->search.tail_row_nodes[i] && !row->item[i].test)
                tail_usable = false;
        }
        if (tail_usable) {
            const Size_t size = REG_ROW_SIZE(row->count);
            Newxc(RExC_rxi->regtail_row, size, char, struct reg_tail_row);
            Copy(row, RExC_rxi->regtail_row, size, char);
        }
    }
    if (tail_usable) {
        RExC_rxi->regtail_flags = tree->search.tail_flags;
        RExC_rxi->regtail_back = tree->search.tail_back;
    }
    else
        RExC_rxi->regtail_class = 0;
    /* A pattern that can only match at the start of the subject has
     * one candidate start. An automaton built from a trie is for
     * searching, and re_intuit_start() does not use one, so the
     * attempt would be set up only for the trie to fail. A plain class
     * of the first characters lets it reject the subject itself. */
    SV *search_chars = NULL;
#ifdef TRIE_STCLASS
    if (tree->start_class_offset && tree->search.trie_first_chars
        && REGNODE_TYPE(OP(REGNODE_p(tree->start_class_offset))) == TRIE
        && (tree->search.anchors & (PREGf_ANCH_SBOL | PREGf_ANCH_MBOL
                                    | PREGf_ANCH_GPOS)) == PREGf_ANCH_SBOL)
        search_chars = tree->search.trie_first_chars;
#endif
    if (tree->start_class_offset && !RExC_contains_locale
        && OP(REGNODE_p(tree->start_class_offset)) == POSIXU
        && POSIX_CLASS(REGNODE_p(tree->start_class_offset)) == CC_ENUM_DIGIT_
        && !(tree->search.anchors & (PREGf_ANCH | PREGf_IMPLICIT | PREGf_SKIP))
        && !tree->search.checks[NU_CHECK_FIXED].id
        && !tree->search.checks[NU_CHECK_FLOATING].id)
    {
        /* A bitmap skips invariant non-digits cheaply. Keep the emitted
         * class when its node, or a PLUS around it, can answer the
         * whole match. Both have END as the first node's continuation. */
        const regnode *after = regnext(RExC_rxi->program + 1);
        if (after && OP(after) != END)
            search_chars = PL_XPosix_ptrs[CC_ENUM_DIGIT_];
    }
    if (tree->start_class_offset && !search_chars) {
        regnode *first = REGNODE_p(tree->start_class_offset);
#ifdef TRIE_STCLASS
        /* Prefix extraction can leave an EXACT in front of the trie. */
        if (REGNODE_TYPE(OP(first)) == TRIE)
            RExC_rxi->regstclass = construct_ahocorasick_from_trie(
                                                      pRExC_state, first, 0);
        else
#endif
        if (OP(first) == EXACTFS || OP(first) == LNBREAK
            || REGNODE_TYPE(OP(first)) == BOUND
            || REGNODE_TYPE(OP(first)) == NBOUND
            || (REGNODE_TYPE(OP(first)) == EXACT
                ? isEXACTFish(OP(first)) : REGNODE_SIMPLE(OP(first))))
            RExC_rxi->regstclass = first;
    }
    else if (search_chars || tree->search.initial_chars) {
        regnode_ssc ssc;
        Zero(&ssc, 1, regnode_ssc);
        set_ANYOF_SYNTHETIC(&ssc);
        ssc.invlist = search_chars ? search_chars : tree->search.initial_chars;
        ANYOF_POSIXL_SET_TO_BITMAP(&ssc, search_chars
                                         ? 0 : tree->search.initial_posixl);
        /* nurex_costly_start() judges the planner's initial_chars. */
        if (is_ssc_worth_it(pRExC_state, &ssc)
            || (!search_chars && nurex_costly_start(pRExC_state)))
            S_install_start_class(aTHX_ pRExC_state, &ssc);
        else {
            DECLARE_AND_GET_RE_DEBUG_FLAGS;
            DEBUG_OPTIMISE_r(re_printf("  start class too broad to filter starts\n"));
        }
    }
    if (tree->search.boundary_first && tree->start_class_offset
        && RExC_rxi->regstclass == REGNODE_p(tree->start_class_offset))
    {
        U8 bytes[(REG_BYTE_SET_END + 8) / 8] = { 0 };
        for (unsigned c = 0; c <= REG_BYTE_SET_END; c++)
            if (REG_BYTE_SET_HAS(tree->search.boundary_first, c))
                bytes[c >> 3] |= (U8)(1U << (c & 7));
        const U32 slot = reg_add_data(pRExC_state, STR_WITH_LEN("b"));
        RExC_rxi->data->data[slot] = newSVpvn((const char *)bytes, sizeof(bytes));
        RExC_rx->intflags |= PREGf_BOUND_FIRST;
    }
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (maps.source) {
        if (tree->start_class_offset && !search_chars
            && RExC_rxi->regstclass == REGNODE_p(tree->start_class_offset)
            && tree->search.start_class < tree->count) {
            const nurex_node *node = tree->nodes[tree->search.start_class];
            /* A merged class's first arm keeps its old quantifier offset
             * when a repeat moves down from the choice. Use all arms. */
            const bool merged = node->kind == NU_SET && NUREX_SET_ID(node) >= tree->source_sets;
            const U32 end = node->quantified && !merged
                ? MIN(node->quant_start, node->end) : node->end;
            if (node->start < end)
                S_nurex_record_search_node(aTHX_ tree, &maps, node, 's',
                                            node->start, end, !node->quantified);
        }
        if (RExC_rxi->regendclass) {
            const nurex_node *node = tree->nodes[tree->search.end_class];
            S_nurex_record_search_node(aTHX_ tree, &maps, node, 'e', node->start, node->end, TRUE);
        }
    }
#endif
    for (unsigned i = 0; i < NU_CHECK_SLOTS; i++) {
        const nurex_literal_check *check = &tree->search.checks[i];
        if (!check->id || check->offset.min > minlen
            || check->chars > minlen - check->offset.min)
            continue;
        /* In /(a+)/ the first 'a' already satisfies the floating
         * check. In /(a+)$/ the last 'a' must also precede the end. */
        if (i == NU_CHECK_FLOATING && lengths[NU_CHECK_FIXED] == check->chars) {
            const nurex_literal_check *fixed = &tree->search.checks[NU_CHECK_FIXED];
            if (fixed->offset.min == check->offset.min
                && (!check->tail || fixed->tail)
                && fixed->bytes == check->bytes
                && memEQ(nurex_check_text(tree, fixed), nurex_check_text(tree, check),
                         check->bytes))
                continue;
        }
        struct reg_substr_datum *dest = &RExC_rx->substrs->data[i];
        struct scan_data_substrs sub = { 0 };
        sub.str = newSVpvn_flags(nurex_check_text(tree, check), check->bytes,
                                 SVs_TEMP | (tree->utf8 ? SVf_UTF8 : 0));
        if (check->tail)
            sub.flags |= SF_BEFORE_SEOL;
        sub.min_offset = check->offset.min;
        sub.max_offset = check->offset.max;
        sub.minlenp = &minlen;
        if (S_setup_longest(aTHX_ pRExC_state, dest, &sub, check->chars)) {
            /* The earliest occurrence and shortest suffix can come
             * from different arms. In (?>[xy]a)b|b+[bc] the first b
             * can start at zero, but it can also end the match. Bound
             * the suffix using the largest of the arm minima. */
            if (check->latest_min > check->offset.min)
                dest->end_shift = MAX(0, minlen - check->latest_min - check->chars);
            dest->min_offset = sub.min_offset;
            dest->max_offset = sub.max_offset;
            (void)REG_KEEP_SV(sub.str);
            lengths[i] = check->chars;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
            if (maps.source)
                S_nurex_record_search_word(aTHX_ tree, &maps, check,
                                           i == NU_CHECK_FIXED ? 'a' : 'f');
#endif
        }
    }
    if (tree->search.check_all && lengths[NU_CHECK_FIXED] > 0)
        RExC_rx->extflags |= RXf_CHECK_ALL;
    /* Prefer the floating check when the two are equally long. */
    const SSize_t fixed = lengths[NU_CHECK_FIXED];
    const SSize_t floating = lengths[NU_CHECK_FLOATING];
    if (fixed >= 0 || floating >= 0)
        S_select_check_substr(aTHX_ pRExC_state,
                              MAX(fixed, 0) <= MAX(floating, 0)
                              ? NU_CHECK_FLOATING : NU_CHECK_FIXED);

    /* A tail floor that only counts back from the end is the start
     * that a fixed check string found at the end already gives, as in
     * /\.cpp\z/. Leave it to the check string, which is one search,
     * where the floor would be worked out again for each of them. */
    const nurex_literal_check * const last = &tree->search.checks[NU_CHECK_FIXED];
    if (fixed > 0 && fixed > floating && last->tail
        && last->offset.min == last->offset.max
        && RExC_rxi->regtail_flags && !RExC_rxi->regtail_class
        && !RExC_rxi->regtail_row
        && !(RExC_rxi->regtail_flags & REG_TAIL_HEAD))
    {
        RExC_rxi->regtail_flags = 0;
        RExC_rxi->regtail_back = 0;
    }
    return minlen;
}
