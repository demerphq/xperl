/*
 *     Individuality, the thing which most humans held more precious
 *     than anything else about themselves, was somehow cheapened by
 *     the ease with which a Changer could ignore it as a limitation
 *     and use it as a disguise.
 *
 *     [Iain M. Banks, _Consider Phlebas_]
 */

/* Nurex tree transformations. Start at Perl_nurex_rewrite() below.
 *
 * The order determines what each pass can see. For example, in
 * (a)\1+a+ binding has already identified the capture. Replacing the
 * reference with its known character exposes two adjacent runs of 'a'.
 * Literal joining leaves quantified atoms alone. The sum pass can now
 * make (a)a{2,} if the continuation cannot observe duplicate retries.
 *
 * There are two places where a change of shape needs a fresh preorder
 * index. Reducing alternatives to classes can remove whole arms before
 * literal joining. Later S_nurex_rewrite_tree() applies a batch of edits
 * using the old array to locate operands and the links to find their
 * new neighbours. It prints the result while both views are available,
 * then publishes the surviving nodes for analysis.
 */

#ifdef PERL_EXT_RE_BUILD
#  include "re_top.h"
#endif

#include "EXTERN.h"
#define PERL_IN_REGEX_ENGINE
#define PERL_IN_REGCOMP_ANY
#define PERL_IN_REGCOMP_NUREX_REWRITE_C
#include "perl.h"

#ifdef PERL_IN_XSUB_RE
#  include "re_comp.h"
#else
#  include "regcomp.h"
#endif
#include "invlist_inline.h"
#include "unicode_constants.h"
#include "regcomp_internal.h"
#include "regcomp_nurex_inline.h"

/* Only characters absent from every fold can join either an exact or
 * a folded neighbour. This excludes parts of multi-character folds. */
static void
S_nurex_mark_nonfolding(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_MARK_NONFOLDING;

    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        if (node->kind != NU_LITERAL || !NUREX_LITERAL(node).match_length
            || (node->op != EXACTF && node->op != EXACTFU && node->op != EXACTFAA))
            continue;

        const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
        const U8 *end = p + NUREX_LITERAL(node).match_length;
        for (; p < end; p += tree->utf8 ? UTF8SKIP(p) : 1) {
            if (nurex_in_fold(tree, p, end))
                break;
        }
        if (p == end)
            node->op = EXACT_NF;
    }
}

/* Return the opcode family used to compare neighbouring literals.
 * For example, EXACTFLU8 and EXACTFL both use locale folding. Zero
 * rules out joining. */
static U16
S_nurex_join_op(U16 op)
{
    PERL_ARGS_ASSERT_NUREX_JOIN_OP;

    switch (op) {
        case EXACT:
        case EXACTL:
        case EXACT_NF:
        case EXACTF:
        case EXACTFS:
        case EXACTFAA:
        case EXACTFL:
        case EXACTFU:
            return op;
        case EXACTFLU8:
            return EXACTFL;
        case EXACTFUP:
            return EXACTFU;
        case EXACTFAA_NO_TRIE:
            return EXACTFAA;
        default:
            return 0;
    }
}

/* A fold can cross the boundary between two separately decoded atoms.
 * Move the suffix to the next node if joining would exceed the longest
 * LEXACTF. Check again at the new boundary for overlapping folds. */
static void
S_nurex_split_fold(struct nurex_tree *tree, nurex_node *first,
                   nurex_node *next, bool utf8)
{
    PERL_ARGS_ASSERT_NUREX_SPLIT_FOLD;

    const U8 *pool = (const U8 *)tree->literals;
    const U8 *start = pool + NUREX_OFFSET(first);
    const U8 *end = pool + tree->used;
    const U8 *split = pool + NUREX_OFFSET(next);
    const U8 *right = split + NUREX_LITERAL(next).match_length;
    for (;;) {
        const U8 *p = split;
        const U8 *boundary = split;
        if (first->op == EXACTF && nurex_sharp_s_pair(split[-1], *split))
            boundary = split - 1;
        for (int i = 1; i < UTF8_MAX_FOLD_CHAR_EXPAND && p > start; i++) {
            p--;
            if (utf8) {
                while (p > start && UTF8_IS_CONTINUATION(*p))
                    p--;
            }
            const STRLEN bytes = utf8 ? is_MULTI_CHAR_FOLD_utf8_safe(p, end)
                                      : is_MULTI_CHAR_FOLD_latin1_safe(p, end);
            if (bytes > (STRLEN)(split - p))
                boundary = p;
        }
        if (boundary == split)
            break;
        if (boundary == start || right - boundary > (SSize_t)MAX_LONG_STR_LEN)
            return;
        split = boundary;
    }
    if (split != pool + NUREX_OFFSET(next)) {
        NUREX_LITERAL(first).match_length = split - start;
        NUREX_OFFSET(next) = split - pool;
        NUREX_LITERAL(next).match_length = right - split;
        if (first->op == EXACTFUP || first->op == EXACTFAA_NO_TRIE
            || first->op == EXACTFL)
            next->op = first->op;
        if (!utf8 && next->op == EXACTFU
            && nurex_contains_ss((const char *)split, NUREX_LITERAL(next).match_length))
            next->op = EXACTFUP;
    }
}

/* A /d word that contains ss or an upper Latin-1 character needs
 * EXACTF. Keep independent ASCII neighbours available for EXACTFU or a
 * single-byte mask. Never separate the parts of a possible Unicode fold. */
static bool
S_nurex_separate_depends(const struct nurex_tree *tree, const nurex_node *left,
                         const nurex_node *right)
{
    PERL_ARGS_ASSERT_NUREX_SEPARATE_DEPENDS;

    const U8 *start = (const U8 *)tree->literals + NUREX_OFFSET(left);
    const U8 *boundary = (const U8 *)tree->literals + NUREX_OFFSET(right);
    const U8 *end = (const U8 *)tree->literals + tree->used;
    /* A leading Latin-1 fold already requires EXACTF. Keep its ASCII
     * suffix in the word so the start scan can check the whole run. */
    if (!isASCII(*start) || nurex_sharp_s_pair(boundary[-1], *boundary))
        return false;
    const bool independent = nurex_ascii_fold(tree, left);
    bool next_independent = nurex_ascii_fold(tree, right);

    /* If the whole pattern fits in one EXACTF, the start scan can
     * check all of /abc\xDFxyz/di. Otherwise keep the ASCII prefix:
     * it may supply a trie word or a longer check than a single
     * initial character. Plain wrappers include the one from qrstr.
     * Only the first word can trigger this walk, and its possible
     * joins are bounded by the 255-byte instruction limit. */
    if (independent != next_independent
        && NUREX_OFFSET(left) == 0 && tree->used <= U8_MAX
        && !tree->features.alternatives && !tree->features.quantifiers)
    {
        U32 i;
        for (i = 0; i < tree->count; i++) {
            const nurex_node *part = tree->nodes[i];
            if (part->kind != NU_SEQUENCE && part->kind != NU_CHOICE
                && !(part->kind == NU_LITERAL && part->op == EXACTF))
                break;
        }
        /* An all-ASCII word can also depend on /d because of ss.
         * Keep the existing split rules for its independent letters. */
        if (i == tree->count) {
            for (const U8 *p = start; p < end; p++)
                if (!isASCII(*p))
                    return false;
        }
    }
    /* An isolated s can still join the following dependent atom. */
    if (next_independent && NUREX_LITERAL(right).length == 1 && *boundary == 's'
        && right->after < tree->nodes[right->parent]->after)
    {
        const nurex_node *next = tree->nodes[right->after];
        if (next->kind == NU_LITERAL && !next->quantified && next->op == EXACTF
            && !nurex_ascii_fold(tree, next))
            next_independent = false;
    }
    if (independent == next_independent
        || !isALPHA_A(independent ? boundary[-1] : *boundary))
        return false;
    for (const U8 *p = boundary; p > start
         && boundary - p < UTF8_MAX_FOLD_CHAR_EXPAND - 1; )
    {
        p--;
        if (is_MULTI_CHAR_FOLD_latin1_safe(p, end) > (STRLEN)(boundary - p))
            return false;
    }
    return true;
}

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
/* Show the debugger the tree after one edit within a rewrite pass.
 * The pass reports its own snapshot once it is complete. Call this
 * only where the links describe a whole tree. */
static void
S_nurex_ast_edit(pTHX_ const struct nurex_tree *tree, const char *format, ...)
{
    va_list args;
    SV *const stage = sv_2mortal(newSVpvs("edit: "));

    va_start(args, format);
    sv_vcatpvf(stage, format, &args);
    va_end(args);
    tree->debug_ast(aTHX_ tree, SvPV_nolen_const(stage));
}

#  define NUREX_AST_EDIT(tree, args) STMT_START {                          \
        if ((tree)->debug_ast)                                             \
            S_nurex_ast_edit args;                                         \
    } STMT_END
#else
#  define NUREX_AST_EDIT(tree, args) NOOP
#endif

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
/* Keep the surviving spelling first, followed by ranges supplied
 * by the parts a rewrite removes. */
static SV *
S_nurex_source_parts(pTHX_ struct nurex_tree *tree, const nurex_node *first)
{
    SV **const entry = av_fetch(tree->source_parts, first->origin, 1);
    SV *const owner = *entry;
    if (!SvPOK(owner)) {
        const U32 original[] = { first->start, first->end };
        sv_setpvn(owner, (const char *)original, sizeof(original));
    }
    return owner;
}

static void
S_nurex_add_source_part(pTHX_ SV *owner, U32 start, U32 end)
{
    const U32 added[] = { start, end };
    sv_catpvn(owner, (const char *)added, sizeof(added));
}

/* A join keeps the first node's spelling for the deparser. Save the
 * absorbed spellings separately so the debugger can show them too. */
static void
S_nurex_join_source_parts(pTHX_ struct nurex_tree *tree, const nurex_node *first,
                          const nurex_node *next)
{
    SV *const owner = S_nurex_source_parts(aTHX_ tree, first);
    SV **const joined = av_fetch(tree->source_parts, next->origin, 0);
    if (joined) {
        STRLEN len;
        const char *const parts = SvPV(*joined, len);
        sv_catpvn(owner, parts, len);
    } else {
        S_nurex_add_source_part(aTHX_ owner, next->start, next->end);
    }
}
#endif

/* Join once, before structural rewrites, while normalization guarantees
 * that consecutive literals occupy consecutive bytes. A later splice
 * can put unrelated slices of the pool next to each other. */
static U32
S_nurex_join_literals(struct nurex_tree *tree, U32 id, U32 previous, bool utf8)
{
    PERL_ARGS_ASSERT_NUREX_JOIN_LITERALS;

    nurex_node *node = tree->nodes[id];
    if (node->kind == NU_LITERAL) {
        const U16 op = nurex_join_op(node->op);
        /* A fold can go from one of the others to the next as they are, and
         * the edges of each have been looked at. */
        if (NUREX_PENDING_FOLD(tree) && op != EXACT_NF && op != EXACTFL)
            return 0;
        /* EXACTL checks the first character for wide locale warnings.
         * Leave the original boundaries in a UTF-8 pattern. */
        if (!op || node->quantified || (op == EXACTL && utf8)
            || (op == EXACTFS && node->fold_charset == REGEX_LOCALE_CHARSET))
            return 0;
        if (previous) {
            nurex_node *first = tree->nodes[previous];
            assert(NUREX_OFFSET(first) + NUREX_LITERAL(first).match_length == NUREX_OFFSET(node));
            const U16 prior = nurex_join_op(first->op);
            const STRLEN joined = (STRLEN)NUREX_LITERAL(first).match_length
                                + NUREX_LITERAL(node).length;
            if (op == EXACTFS || prior == EXACTFS) {
                if (op != prior || node->fold_charset != first->fold_charset
                    || joined > MAX_LONG_STR_LEN)
                    return id;
            }
            else if ((op == EXACT_NF || prior == EXACT_NF)
                && op != EXACTFL && prior != EXACTFL
                && op != EXACTL && prior != EXACTL)
            {
                const U16 text_op = op == EXACT_NF ? prior : op;
                if (joined > (isEXACTFish(text_op) ? MAX_LONG_STR_LEN : U8_MAX))
                    return id;
                if (prior == EXACT_NF)
                    first->op = node->op;
            }
            else if (op == prior) {
                /* A fold can match across any two folding pieces, so keep
                 * them in one node. Long EXACT text is packed when it is
                 * emitted. */
                const bool folds = op != EXACT && op != EXACTL;
                if (joined > (folds ? MAX_LONG_STR_LEN : U8_MAX)) {
                    if (folds)
                        nurex_split_fold(tree, first, node, utf8);
                    return id;
                }
                if (op == EXACTF && joined <= U8_MAX
                    && nurex_separate_depends(tree, first, node))
                    return id;
                const char *boundary = tree->literals + NUREX_OFFSET(node);
                if (!utf8 && op == EXACTFU
                    && (node->op == EXACTFUP
                        || (boundary[-1] == 's' && *boundary == 's')))
                    first->op = EXACTFUP;
                /* A wide character and an ASCII neighbour can form one
                 * locale fold, as in U+02BC and n matching U+0149. */
                else if (node->op == EXACTFL || node->op == EXACTFAA_NO_TRIE)
                    first->op = node->op;
            }
            else
                return id;
            NUREX_LITERAL(first).match_length += NUREX_LITERAL(node).length;
            NUREX_LITERAL(node).match_length = 0;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
            if (tree->source_parts) {
                dTHX;
                S_nurex_join_source_parts(aTHX_ tree, first, node);
                if (first->origin < tree->debug_rewrite_count)
                    tree->debug_rewrites[first->origin].flags |= NU_REWRITE_JOIN;
            }
            if (tree->debug_ast) {
                dTHX;
                S_nurex_ast_edit(aTHX_ tree, "join literal #%u into #%u",
                                 (unsigned)node->origin, (unsigned)first->origin);
            }
#endif
            tree->features.joined = true;
            return previous;
        }
        return id;
    }

    /* Every other node is a boundary. Its children can still join within
     * independent sequences, including within a capture or a repeated body. */
    const U32 incoming = previous;
    const bool transparent = node->kind == NU_SEQUENCE
                          || (node->kind == NU_CHOICE && !node->quantified && !node->lost_copies
                              && tree->nodes[id + 1]->after == node->after);
    for (U32 child = id + 1; child < node->after; child = tree->nodes[child]->after) {
        if (transparent)
            previous = nurex_join_literals(tree, child, previous, utf8);
        else
            (void) nurex_join_literals(tree, child, 0, utf8);
    }
    if (transparent && node->kind == NU_CHOICE && incoming && previous == incoming) {
        node->absorbed = true;
        tree->features.joined = true;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
        if (tree->debug_ast) {
            dTHX;
            S_nurex_ast_edit(aTHX_ tree, "absorb group #%u into the joined literal",
                             (unsigned)node->origin);
        }
#endif
    }
    return transparent ? previous : 0;
}

/* A join can absorb a whole wrapper or use up a literal's text.
 * Distinguish a consumed literal from one that was empty to begin
 * with by checking its original length. */
static bool
S_nurex_removed_by_joining(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_REMOVED_BY_JOINING;

    return node->absorbed
        || (node->kind == NU_LITERAL && !node->quantified
            && NUREX_LITERAL(node).length && !NUREX_LITERAL(node).match_length);
}

#ifndef NUREX_OPTIMIZE_FIXED_REPEATS
#  define NUREX_OPTIMIZE_FIXED_REPEATS 1
#endif
#ifndef NUREX_OPTIMIZE_ATOM_REPEATS
#  define NUREX_OPTIMIZE_ATOM_REPEATS 1
#endif
/* Compile with -DNUREX_OPTIMIZE_CAPTURED_RUN=0 to keep the loop around
 * (a+)+ and (a+)*. */
/* Compile with -DNUREX_OPTIMIZE_NESTED_STAR=0 to keep (?:a*)+ as a
 * nested loop. */
#ifndef NUREX_OPTIMIZE_CAPTURED_RUN
#  define NUREX_OPTIMIZE_CAPTURED_RUN 1
#endif
#ifndef NUREX_OPTIMIZE_NESTED_STAR
#  define NUREX_OPTIMIZE_NESTED_STAR 1
#endif

#ifndef NUREX_OPTIMIZE_REPEAT_RANGES
#  define NUREX_OPTIMIZE_REPEAT_RANGES 1
#endif
#ifndef NUREX_OPTIMIZE_REPEAT_MINIMA
#  define NUREX_OPTIMIZE_REPEAT_MINIMA 1
#endif
#ifndef NUREX_OPTIMIZE_WORD_SUMS
#  define NUREX_OPTIMIZE_WORD_SUMS 1
#endif
#ifndef NUREX_OPTIMIZE_REPEAT_SUMS
#  define NUREX_OPTIMIZE_REPEAT_SUMS 1
#endif

/* The minimum of a product can be zero. Record the proof separately
 * so the rewrite can distinguish products from moved quantifiers. */
enum nurex_product_reason {
    NU_NO_PRODUCT, NU_FIXED_COUNT, NU_UNIT_MINIMUM, NU_OPEN_INNER,
    NU_FIXED_SUFFIX, NU_EMPTY_INNER, NU_OPTIONAL_GROUP, NU_SINGLE_PASS
};

struct nurex_repeat_rewrite {
    U32 atom;            /* Retained leaf, or zero to keep the group */
    U32 min, max;        /* Combined bounds */
    enum nurex_product_reason product;
};

/* The repeat rewrites need a greedy range that permits at least one
 * positive count. An optional run qualifies, but {0} and an inverted
 * range do not. */
static bool
S_nurex_greedy_repeat(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_GREEDY_REPEAT;

    return node->quantified && node->quantifier_mode == NU_GREEDY
        && node->repeat_max && node->repeat_min <= node->repeat_max
        && node->repeat_min < REG_INFTY;
}

/* Can this leaf extend a fixed-width suffix ending in \z? A literal
 * absorbed by its neighbour adds zero here. Its characters are
 * already counted with that neighbour. */
static bool
S_nurex_fixed_suffix_atom(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FIXED_SUFFIX_ATOM;

    if (node->quantified && (!nurex_greedy_repeat(node)
                            || node->repeat_min != node->repeat_max))
        return false;
    if (node->kind == NU_LITERAL)
        return node->op == EXACT && (NUREX_LITERAL(node).match_length
                                     || nurex_removed_by_joining(node));
    return nurex_repeat_rewrite_atom(tree, node);
}

/* Visit children before their wrappers. A parent can use a product already
 * found for its child, so chains need only one planning pass and one splice.
 * In the other direction, the splice walk encounters the outermost plan
 * first. Promoting its atom skips all the plans inside that subtree.
 * NU_OPTIONAL_GROUP and NU_SINGLE_PASS leave the wrapper in place, so
 * the walk must still visit its children. */
static nurex_repeat_rewrite *
S_nurex_plan_repeat_rewrites(pTHX_ const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_REPEAT_REWRITES;

    if (!NUREX_OPTIMIZE_FIXED_REPEATS && !NUREX_OPTIMIZE_ATOM_REPEATS)
        return NULL;
    nurex_node * const *nodes = tree->nodes;
    nurex_repeat_rewrite *repeats = NULL;
    bool checked_retries = false;
    bool merge_retries = false;
    bool checked_backrefs = false;
    bool backrefs = false;
    U32 eos_suffix = 0;
    for (U32 i = tree->count; i > 0; ) {
        const U32 id = --i;
        const nurex_node *group = nodes[id];

        /* Track the fixed suffix of the current sequence in reverse.
         * A candidate's subtree has only repeat wrappers and one atom,
         * so it cannot hide another EOS between the group and its suffix. */
        if (NUREX_OPTIMIZE_REPEAT_RANGES && group->after == id + 1
            && nodes[group->parent]->kind == NU_SEQUENCE)
        {
            if (group->kind == NU_ANCHOR && group->op == EOS
                && !group->quantified && group->after == nodes[group->parent]->after)
                eos_suffix = id;
            else if (group->after == eos_suffix
                     && nodes[eos_suffix]->parent == group->parent
                     && nurex_fixed_suffix_atom(tree, group))
                eos_suffix = id;
        }
        /* (a+)+ matches what (a+) matches and captures the same text.
         * The first iteration takes the whole run. When it gives
         * characters back, later iterations can only take them up
         * again, so every division that starts with j characters ends
         * at j or beyond, and only the single iteration ends at j
         * itself. The first end that lets the rest match is therefore
         * the longest one, reached by one iteration that holds the
         * whole run, which is what the plain group finds first too.
         * Zero iterations of (a+)* leave the group unset, as (a+)?
         * does.
         *
         * How the run was divided must not be observable. A
         * backreference can prefer a shorter last iteration:
         * (a+)+\1 matches "aaa" only as "aa" then "a". Any
         * backreference rules the rewrite out, without working out
         * which groups a name or a branch reset makes it read. So
         * does code that returns a pattern or decides a condition,
         * since it can read $1. A condition on the group only asks
         * whether it is set, which the division does not change. The
         * rest is what merging
         * retries needs. */
        if (NUREX_OPTIMIZE_CAPTURED_RUN && group->kind == NU_CAPTURE
            && nurex_greedy_repeat(group) && group->repeat_min <= 1
            && group->repeat_max == REG_INFTY && group->after - id >= 2)
        {
            const U32 inner = nodes[id + 1]->kind == NU_SEQUENCE
                              && nodes[id + 1]->after == group->after
                              && !nodes[id + 1]->quantified
                            ? id + 2 : id + 1;
            const nurex_node *run = inner < group->after ? nodes[inner] : NULL;
            if (!run || run->after != group->after
                || !nurex_greedy_repeat(run) || !run->repeat_min
                || run->repeat_max != REG_INFTY
                || !nurex_repeat_rewrite_atom(tree, run))
                continue;
            if (!checked_retries) {
                merge_retries = NUREX_OPTIMIZE_REPEAT_RANGES
                             && nurex_can_merge_retries(tree);
                checked_retries = true;
            }
            /* Look for a backreference once, not once for each group.
             * An earlier pass may have replaced the ones the parser
             * saw, so its flag would claim too much. */
            if (merge_retries && !checked_backrefs) {
                for (U32 j = 0; j < tree->count && !backrefs; j++)
                    backrefs = nodes[j]->kind == NU_BACKREF
                        || (nodes[j]->kind == NU_EVAL
                            && (NUREX_EVAL(nodes[j]).mode == NU_DYNAMIC_EVAL
                                || nodes[nodes[j]->parent]->kind
                                   == NU_CONDITIONAL));
                checked_backrefs = true;
            }
            if (!merge_retries || backrefs)
                continue;
            if (!repeats)
                Newxz(repeats, tree->count, nurex_repeat_rewrite);
            repeats[id].product = NU_SINGLE_PASS;
            continue;
        }
        if (group->kind != NU_CHOICE || !group->quantified
            || group->after - id < 3 || nodes[id + 1]->after != group->after)
            continue;
        const U32 child = id + 2;
        const nurex_node *atom = nodes[child];
        const bool simple = NUREX_OPTIMIZE_ATOM_REPEATS && !atom->quantified
                         && atom->kind != NU_LINEBREAK
                         && nurex_simple_repeat(tree, atom);
        if (atom->after != group->after) {
            /* In (?:a(?:)*)* the empty group can only retry the
             * same position. Drop such tails when moving the outer
             * quantifier onto a single test. An empty capture still
             * sets a buffer, so accept only noncapturing groups. */
            if (!simple)
                continue;
            U32 tail = atom->after;
            while (tail < group->after && nodes[tail]->kind == NU_CHOICE
                   && nodes[tail]->after == tail + 2
                   && nodes[tail + 1]->kind == NU_SEQUENCE)
                tail += 2;
            if (tail != group->after)
                continue;
            if (!checked_retries) {
                merge_retries = NUREX_OPTIMIZE_REPEAT_RANGES
                             && nurex_can_merge_retries(tree);
                checked_retries = true;
            }
            if (!merge_retries)
                continue;
        }

        /* (?:a)+ can use the atom's PLUS loop directly. Keep the
         * quantifier mode, including any atomic or lazy boundary.
         * A line break can consume CRLF as a single unit. */
        if (simple) {
            if (!repeats)
                Newxz(repeats, tree->count, nurex_repeat_rewrite);
            repeats[id].atom = child;
            continue;
        }

        if (!NUREX_OPTIMIZE_FIXED_REPEATS || !nurex_greedy_repeat(group))
            continue;

        /* (?:a*)+ matches what a* matches. The first iteration takes
         * the longest run, and each time it gives a character back the
         * later iterations can only return to endpoints already tried
         * before reaching the next shorter one. So first visits descend
         * one character at a time, as they do for the plain star, and
         * zero iterations add only the empty match the star has anyway.
         * A group around a{0,n} reaches every length the same way, up
         * to n characters at a time, so (?:a{0,n}){p,q} is a{0,n*q}.
         * The outer minimum adds nothing, since any iteration can be
         * empty.
         *
         * The nested loop revisits each endpoint many times. In
         * (?:a?){n} it has 2**n ways to fail, so the retries must not
         * be observable.
         *
         * Both loops must be greedy. (?:a?){1,3}? tries one character,
         * then two, three and none, an order no single loop has, and a
         * possessive loop gives up retries that the product would make.
         * The group cannot be a capture, and its body is one test of
         * one character, so no captures are set or cleared here and the
         * capture mode makes no difference. In clear mode an empty
         * iteration past the minimum is rejected, but the group then
         * exits at the same position.
         *
         * A child already reduced to a product from zero has first
         * visits like those of a{0,n}, so it can be the inner loop. */
        const bool from_child = repeats && repeats[child].product
                             && repeats[child].atom && !repeats[child].min;
        if (NUREX_OPTIMIZE_NESTED_STAR && nurex_greedy_repeat(group)
            && (from_child
                || (nurex_greedy_repeat(atom) && !atom->repeat_min
                    && nurex_repeat_rewrite_atom(tree, atom))))
        {
            const U32 inner_max = from_child ? repeats[child].max
                                             : atom->repeat_max;
            const bool open = inner_max == REG_INFTY
                           || group->repeat_max == REG_INFTY;
            /* REG_INFTY means an open bound, so a finite product has to
             * stay below it. */
            if (!open && inner_max > (REG_INFTY - 1) / group->repeat_max)
                continue;
            if (!checked_retries) {
                merge_retries = NUREX_OPTIMIZE_REPEAT_RANGES
                             && nurex_can_merge_retries(tree);
                checked_retries = true;
            }
            if (!merge_retries)
                continue;
            if (!repeats)
                Newxz(repeats, tree->count, nurex_repeat_rewrite);
            const nurex_repeat_rewrite star = {
                from_child ? repeats[child].atom : child, 0,
                open ? REG_INFTY : inner_max * group->repeat_max,
                open ? NU_OPEN_INNER : NU_EMPTY_INNER
            };
            repeats[id] = star;
            continue;
        }

        nurex_repeat_rewrite inner;
        /* The products below need an inner repeat that must consume. */
        if (repeats && repeats[child].product && repeats[child].min)
            inner = repeats[child];
        else if (nurex_greedy_repeat(atom) && atom->repeat_min
                 && nurex_repeat_rewrite_atom(tree, atom))
        {
            const nurex_repeat_rewrite repeat = {
                child, atom->repeat_min, atom->repeat_max, NU_NO_PRODUCT
            };
            inner = repeat;
        }
        else
            continue;

        const U32 outer_min = group->repeat_min, outer_max = group->repeat_max;
        const bool fixed_outer = outer_min == outer_max;
        const bool unbounded_inner = inner.max == REG_INFTY;
        const bool unbounded_outer = outer_max == REG_INFTY;
        const bool unbounded = unbounded_inner || unbounded_outer;
        /* In (?:A{1,n}){p,q}, fix the first iteration at d characters.
         * The rest is the same problem with one fewer iteration. Its
         * shortest endpoint is d + max(p-1,0). Decreasing d by one
         * lowers that endpoint by one and cannot raise the longest.
         * Thus first visits descend without gaps, even if q varies.
         * With a larger inner minimum, (?:a{2,3}){1,2} on aaaa can
         * visit 3 before 4. Require a unique endpoint in that case. */
        const bool unit_minimum = inner.min == 1;
        /* With an open inner bound the first p iterations alone can
         * reach every length from p*m up. Extra iterations can only
         * revisit longer endpoints before the next shorter one.
         * For p = 0, try one iteration then zero. Keeping the group
         * optional preserves the gap between zero and m. */
        const bool optional = !outer_min && !unit_minimum;
        if (optional && (!unbounded_inner || outer_max == 1))
            continue;

        /* Even with an unbounded maximum, the minimum must fit below
         * REG_INFTY. Only multiply a maximum when both bounds are finite. */
        if (outer_min > (REG_INFTY - 1) / inner.min
            || (!unbounded && inner.max > (REG_INFTY - 1) / outer_max))
            continue;

        /* For k outer iterations the possible lengths are [k*m,k*n].
         * An unbounded inner already spans every length from k*m.
         * Otherwise test k*(n-m) >= m-1 at the smallest k. Divide to
         * avoid overflow when there is no finite maximum product. Only
         * the endpoint leaving the fixed suffix before EOS can succeed
         * if a variable count changes the order of the first visits. */
        if (!fixed_outer && !unit_minimum && !unbounded_inner) {
            if (group->after != eos_suffix
                || nodes[eos_suffix]->parent != group->parent)
                continue;
            const U32 gap = inner.min - 1;
            const U32 spread = gap / outer_min + cBOOL(gap % outer_min);
            if (inner.max - inner.min < spread)
                continue;
        }

        /* Fixed outer counts preserve the order of the first visit to
         * each endpoint, but can lose retries there just like ranges. */
        if (!fixed_outer || inner.min != inner.max) {
            if (!checked_retries) {
                merge_retries = NUREX_OPTIMIZE_REPEAT_RANGES
                             && nurex_can_merge_retries(tree);
                checked_retries = true;
            }
            if (!merge_retries)
                continue;
        }
        if (!repeats)
            Newxz(repeats, tree->count, nurex_repeat_rewrite);
        if (optional) {
            repeats[id].product = NU_OPTIONAL_GROUP;
            continue;
        }
        inner.min *= outer_min;
        inner.max = unbounded ? REG_INFTY : inner.max * outer_max;
        inner.product = fixed_outer ? NU_FIXED_COUNT
                      : unit_minimum ? NU_UNIT_MINIMUM
                      : unbounded_inner ? NU_OPEN_INNER : NU_FIXED_SUFFIX;
        repeats[id] = inner;
    }
    return repeats;
}

/* Compare resolved atoms. In particular, [ab] and [ba] have the same
 * members, but a negated class can share its list with a positive one. */
static bool
S_nurex_same_repeat_atom(pTHX_ const struct nurex_tree *tree,
                         const nurex_node *a, const nurex_node *b)
{
    PERL_ARGS_ASSERT_NUREX_SAME_REPEAT_ATOM;

    if (a->kind != b->kind || !nurex_repeat_rewrite_atom(tree, a)
        || !nurex_repeat_rewrite_atom(tree, b))
        return false;
    if (a->kind == NU_LITERAL)
        return NUREX_LITERAL(a).match_length == NUREX_LITERAL(b).match_length
            && memEQ(tree->literals + NUREX_OFFSET(a), tree->literals + NUREX_OFFSET(b),
                     NUREX_LITERAL(a).match_length);
    if (a->kind == NU_CLASS)
        return a->op == b->op;
    if (a->kind == NU_POSIX)
        return a->op == b->op && NUREX_POSIX_ID(a) == NUREX_POSIX_ID(b);
    if (a->kind != NU_SET)
        return false;
    const resolved_regclass *left = &tree->classes[NUREX_SET_ID(a)];
    const resolved_regclass *right = &tree->classes[NUREX_SET_ID(b)];
    return left->invert == right->invert
        && invlistEQ_(left->codepoints, right->codepoints, false);
}

#ifndef NUREX_OPTIMIZE_REPEAT_GAPS
#  define NUREX_OPTIMIZE_REPEAT_GAPS 1
#endif

/* For (?:A{n}){p,q}A{m,m+n-1}, k complete blocks let the tail try
 * kn+m+n-1 down to kn+m. The next interval starts one below that.
 * Divide the endpoint minus m by n to recover the unique block count
 * and tail excess. See perlnurexguts for the retry-order argument. */
static bool
S_nurex_fill_repeat_gaps(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_FILL_REPEAT_GAPS;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    bool changed = false;
    for (U32 i = 1; i < tree->count; i++) {
        nurex_node *group = tree->nodes[i];
        if (group->kind != NU_CHOICE || !group->next
            || !nurex_greedy_repeat(group)
            || group->repeat_min == group->repeat_max)
            continue;
        nurex_node *rest = group->next;
        if (!nurex_greedy_repeat(rest) || rest->repeat_max == REG_INFTY)
            continue;

        /* Products may already have promoted the block's only atom.
         * Use the live links until the batch publishes a new index. */
        nurex_node *arm = group->first_child;
        if (!arm || arm->next || !arm->first_child || arm->first_child->next)
            continue;
        nurex_node *atom = arm->first_child;
        const U32 n = atom->repeat_min;
        if (n < 2 || n != atom->repeat_max || !nurex_greedy_repeat(atom)
            || rest->repeat_max - rest->repeat_min != n - 1
            || !nurex_same_repeat_atom(tree, atom, rest))
            continue;

        /* REG_INFTY represents an open bound, never a finite count. */
        const U32 p = group->repeat_min, q = group->repeat_max;
        if (p > (REG_INFTY - 1 - rest->repeat_min) / n
            || (q != REG_INFTY && q > (REG_INFTY - 1 - rest->repeat_max) / n))
            continue;
        atom->repeat_min = p * n + rest->repeat_min;
        atom->repeat_max = q == REG_INFTY ? REG_INFTY : q * n + rest->repeat_max;
        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u fills gaps of size %u after parse #%u\n",
            (unsigned)rest->origin, (unsigned)n - 1, (unsigned)group->origin));
        nurex_detach(rest);
        nurex_replace(group, atom);
        changed = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u fills the gaps of #%u and takes #%u",
                              (unsigned)atom->origin, (unsigned)group->origin,
                              (unsigned)rest->origin));
    }
    return changed;
}

/* Write each count as its minimum plus a choice of extra characters.
 * Moving all minima to the front leaves the same ordered choices. For
 * example, a{1,2}a{2,3} becomes a{3,4}a?, visiting 5, 4, 4, 3. On aaa
 * the first loop now leaves no room for extras. We never try a prefix
 * that would starve a later loop of its minimum.
 *
 * Keep the first leaf for the minimum and the first variable count.
 * Every subsequent variable count keeps its own leaf. */
static void
S_nurex_move_repeat_minima(nurex_node *first, const nurex_node *end,
                           U32 minimum)
{
    PERL_ARGS_ASSERT_NUREX_MOVE_REPEAT_MINIMA;

    bool have_choice = false;
    for (nurex_node *node = first; node != end; ) {
        nurex_node *next = node->next;
        const U32 extra = node->repeat_max - node->repeat_min;
        if (extra && have_choice) {
            node->repeat_min = 0;
            node->repeat_max = extra;
        }
        else {
            if (extra) {
                assert(minimum + extra < REG_INFTY);
                first->repeat_min = minimum;
                first->repeat_max = minimum + extra;
                have_choice = true;
            }
            if (node != first)
                nurex_detach(node);
        }
        node = next;
    }
}

/* Return the first test of a candidate word. The sum pass checks each
 * pair of tests together. Use live links since the input index still
 * includes literals absorbed by their neighbours. */
static const nurex_node *
S_nurex_repeat_word(const nurex_node *group)
{
    PERL_ARGS_ASSERT_NUREX_REPEAT_WORD;

    if (!NUREX_OPTIMIZE_WORD_SUMS || group->kind != NU_CHOICE)
        return NULL;
    const nurex_node *arm = group->first_child;
    if (!arm || arm->next)
        return NULL;
    return arm->first_child;
}

/* For each length of the first greedy run, the second run tries an
 * interval in descending order. Giving back one character shifts that
 * interval left by one. Only the shortest endpoint can be new.
 *
 * Products have promoted leaves out of their groups. The input index
 * still lists those leaves in order, but only the links tell us which
 * ones are now neighbours. Finish each run before changing its links. */
static bool
S_nurex_sum_repeats(pTHX_ const RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_SUM_REPEATS;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    const struct nurex_tree *tree = pRExC_state->nurex;
    /* Moving minima preserves visits from a given start, but the
     * stronger prefix can change which starts the search tries. */
    const bool move_minima = NUREX_OPTIMIZE_REPEAT_MINIMA
                          && !(RExC_seen & (NU_SEEN_VERB_OR_CODE | REG_GPOS_SEEN));

    bool checked_retries = false;
    bool merge_retries = false;
    bool changed = false;
    for (U32 i = 1; i + 1 < tree->count; i++) {
        nurex_node *first = tree->nodes[i];
        if (!first->next || !nurex_greedy_repeat(first))
            continue;
        const nurex_node *word = nurex_repeat_word(first);
        U32 min = first->repeat_min, max = first->repeat_max;
        bool keep_choices = false;
        nurex_node *last = first;
        for (nurex_node *next = first->next; next; next = next->next) {
            if (!nurex_greedy_repeat(next))
                break;
            if (word) {
                /* Each copy must have one endpoint. A class can match
                 * different characters in successive copies, provided
                 * both loops perform the same test at each position. */
                const nurex_node *a = word, *b = nurex_repeat_word(next);
                for (; a && b; a = a->next, b = b->next) {
                    if (a->quantified || b->quantified || a->kind != b->kind)
                        break;
                    if (a->kind == NU_LITERAL) {
                        const U32 len = NUREX_LITERAL(a).match_length;
                        if (a->op != EXACT || b->op != EXACT || !len
                            || len != NUREX_LITERAL(b).match_length
                            || memNE(tree->literals + NUREX_OFFSET(a),
                                     tree->literals + NUREX_OFFSET(b), len))
                            break;
                    }
                    else if (!nurex_same_repeat_atom(tree, a, b))
                        break;
                }
                if (a || b)
                    break;
            }
            else if (!nurex_same_repeat_atom(tree, first, next))
                break;
            const bool open = max == REG_INFTY || next->repeat_max == REG_INFTY;
            if (next->repeat_min >= REG_INFTY - min
                || (!open && next->repeat_max >= REG_INFTY - max))
                break;
            /* A fixed count shifts every endpoint by the same amount.
             * Two variable counts can reach one endpoint by more
             * than one partition. Keep both choices if retries matter. */
            if (min != max && next->repeat_min != next->repeat_max) {
                if (!checked_retries) {
                    merge_retries = nurex_can_merge_retries(tree);
                    checked_retries = true;
                }
                if (!merge_retries) {
                    if (open || !move_minima)
                        break;
                    keep_choices = true;
                }
            }
            min += next->repeat_min;
            max = open ? REG_INFTY : max + next->repeat_max;
            last = next;
        }
        if (last == first)
            continue;
        i = last->after - 1;  /* Skip this run in the input index. */
        if (keep_choices && min == first->repeat_min
            && first->repeat_min != first->repeat_max)
            continue;  /* All later counts are already optional. */

        nurex_node *end = last->next;
        DEBUG_OPTIMISE_MORE_r({
            U32 count = 0;
            for (const nurex_node *n = first; n != end; n = n->next)
                count++;
            re_printf("  parse #%u through #%u %s %u adjacent %srepeats\n",
                      (unsigned)first->origin, (unsigned)last->origin,
                      keep_choices ? "move minima for" : "combine",
                      (unsigned)count, word ? "word " : "");
        });
        if (keep_choices)
            nurex_move_repeat_minima(first, end, min);
        else {
            first->repeat_min = min;
            first->repeat_max = max;
            while (first->next != end)
                nurex_detach(first->next);
        }
        changed = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "%s adjacent repeats #%u through #%u",
                              keep_choices ? "move the minima of" : "sum",
                              (unsigned)first->origin, (unsigned)last->origin));
    }
    return changed;
}

/* Only links describe the live tree during a rewrite. The preorder
 * index still addresses the input of the pass, including detached nodes.
 * Their storage belongs to the compilation arena. */
static void
S_nurex_detach(nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_DETACH;

    assert(node->up);
    if (node->prev)
        node->prev->next = node->next;
    else
        node->up->first_child = node->next;
    if (node->next)
        node->next->prev = node->prev;
    else
        node->up->last_child = node->prev;
    node->up = node->prev = node->next = NULL;
}

/* A replacement can be a new subtree or a descendant of the old one.
 * The root is a permanent container for the pattern. */
static void
S_nurex_replace(nurex_node *old_node, nurex_node *replacement)
{
    PERL_ARGS_ASSERT_NUREX_REPLACE;

    assert(old_node != replacement && old_node->up);
    if (replacement->up)
        nurex_detach(replacement);
    replacement->up = old_node->up;
    replacement->prev = old_node->prev;
    replacement->next = old_node->next;
    if (replacement->prev)
        replacement->prev->next = replacement;
    else
        replacement->up->first_child = replacement;
    if (replacement->next)
        replacement->next->prev = replacement;
    else
        replacement->up->last_child = replacement;
    old_node->up = old_node->prev = old_node->next = NULL;
}

#ifdef DEBUGGING
/* Each node's children must partition [id + 1, after). Walk the child
 * links and advance through the index independently. Every edge is
 * checked once, without recursion or a second copy of the index. */
static void
S_nurex_check_index(const struct nurex_tree *tree, U32 captures)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_INDEX;

    assert(tree->index_current);
    assert(tree->count && tree->count <= tree->capacity);
    assert(tree->nodes[0] == tree->root && tree->root);
    assert(!tree->root->up && !tree->root->prev && !tree->root->next);
    assert(!tree->root->parent && tree->root->after == tree->count);

    U32 seen = 0;
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        assert(node && id < node->after && node->after <= tree->count);
        if (node->kind == NU_CAPTURE) {
            assert(NUREX_CAPTURE_ID(node) && NUREX_CAPTURE_ID(node) <= captures);
            assert(NUREX_CAPTURE_ID(node) < tree->capture_capacity);
            assert(tree->captures[NUREX_CAPTURE_ID(node)].node == id);
            seen++;
        }

        if (node->kind == NU_LITERAL) {
            assert(NUREX_OFFSET(node) <= tree->used);
            assert(NUREX_LITERAL(node).match_length
                   <= tree->used - NUREX_OFFSET(node));
        }
        if (node->kind == NU_SET)
            assert(NUREX_SET_ID(node) < tree->set_count);
        if (node->kind == NU_CALL || node->kind == NU_BACKREF)
            assert(NUREX_REF(node).target <= captures);
        if (node->kind == NU_ANCHOR || node->kind == NU_CLASS)
            assert(node->op);
        if (node->kind == NU_CLASS)
            assert(node->op == REG_ANY || node->op == SANY);

        U32 slot = id + 1;
        const nurex_node *prev = NULL;
        for (const nurex_node *child = node->first_child; child;
             child = child->next)
        {
            assert(slot < node->after && tree->nodes[slot] == child);
            assert(child->up == node && child->parent == id);
            assert(child->prev == prev);
            assert(slot < child->after && child->after <= node->after);
            slot = child->after;
            prev = child;
        }
        assert(slot == node->after && prev == node->last_child);
    }
    assert(seen == captures);
}
#endif

/* Publish a dense preorder view for the next pass. Follow parent links
 * back up so a deeply nested pattern needs no auxiliary traversal stack.
 * The cached parent index of each open node leads to the previous one. */
static void
S_nurex_index_tree(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_INDEX_TREE;
    assert(!tree->index_current);

    U32 parent = 0;
    U32 count = 0;
    nurex_node *node = tree->root;
    while (node) {
        if (count == tree->capacity && !nurex_grow_index(tree)) {
            /* diag_listed_as: Regexp out of space in regex m/%s/ */
            Perl_croak(aTHX_ "Regexp out of space");
        }
        const U32 id = count++;
        tree->nodes[id] = node;
        node->parent = parent;
        if (node->kind == NU_CAPTURE)
            tree->captures[NUREX_CAPTURE_ID(node)].node = id;
        assert(!node->up || tree->nodes[parent] == node->up);
        assert(!node->first_child == !node->last_child);
        if (node->first_child) {
            assert(!node->first_child->prev);
            parent = id;
            node = node->first_child;
            continue;
        }
        for (;;) {
            node->after = count;
            if (node->next) {
                assert(node->next->prev == node);
                node = node->next;
                break;
            }
            assert(!node->up || node->up->last_child == node);
            node = node->up;
            if (!node)
                break;
            parent = node->parent;
        }
    }
    tree->count = count;
}

/* Index a tree whose groups were taken apart or replaced, and count again
 * what was counted while parsing. Give the literals their text in the order
 * in which they are in the pattern, which is what joining them relies on. */
static void
S_nurex_renumber(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_RENUMBER;

#ifdef DEBUGGING
    tree->index_current = false;
#endif
    nurex_index_tree(tree);
#ifdef DEBUGGING
    tree->index_current = true;
#endif
    /* Captures are numbered in the order in which they open. */
    U16 *captures;
    Newx(captures, tree->count + 1, U16);
    SAVEFREEPV(captures);
    captures[0] = 0;
    for (U32 i = 0; i < tree->count; i++)
        captures[i + 1] = captures[i] + (tree->nodes[i]->kind == NU_CAPTURE);
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *node = tree->nodes[i];
        assert(node->kind != NU_CAPTURE || node->last_capture == captures[node->after]);
        if (node->kind != NU_CAPTURE) {
            node->capture_floor = captures[i];
            node->last_capture = captures[node->after];
        }
    }

    STRLEN bytes = 0;
    U32 quantifiers = 0;
    tree->features.literals = 0;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        quantifiers += node->quantified;
        if (node->kind == NU_LITERAL) {
            bytes += NUREX_LITERAL(node).match_length;
            tree->features.literals++;
        }
    }
    tree->features.quantifiers = quantifiers;
    if (bytes > U32_MAX) {
        /* diag_listed_as: Regexp out of space in regex m/%s/ */
        Perl_croak(aTHX_ "Regexp out of space");
    }
    char *literals;
    Newx(literals, bytes + 1, char);
    SAVEFREEPV(literals);
    U32 used = 0;
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *node = tree->nodes[i];
        if (node->kind != NU_LITERAL)
            continue;
        const U32 length = NUREX_LITERAL(node).match_length;
        Copy(tree->literals + NUREX_OFFSET(node), literals + used, length, char);
        NUREX_OFFSET(node) = used;
        used += length;
    }
    tree->literals = literals;
    tree->used = used;
    tree->literal_capacity = (U32)bytes + 1;
}

/* Make room for one more class and return its number. */
static U32
S_nurex_add_class(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_ADD_CLASS;

    if (tree->set_count == tree->set_capacity) {
        const Size_t limit = MIN(U32_MAX, Size_t_MAX / sizeof(*tree->classes));
        if (tree->set_capacity > limit / 2) {
            /* diag_listed_as: Regexp out of space in regex m/%s/ */
            Perl_croak(aTHX_ "Regexp out of space");
        }
        const U32 capacity = tree->set_capacity ? 2 * tree->set_capacity : 4;
        Renew(tree->classes, capacity, resolved_regclass);
        tree->set_capacity = capacity;
    }
    return tree->set_count++;
}

#ifdef DEBUGGING
/* Spell the repeat counts using the short forms where possible.
 * The caller supplies any lazy or possessive modifier. */
static void
S_nurex_print_bounds(pTHX_ SV *out, U32 min, U32 max)
{
    PERL_ARGS_ASSERT_NUREX_PRINT_BOUNDS;

    if (max == REG_INFTY) {
        if (min < 2)
            sv_catpv(out, min ? "+" : "*");
        else
            sv_catpvf(out, "{%u,}", (unsigned)min);
    }
    else if (!min && max == 1)
        sv_catpvs(out, "?");
    else if (min == max)
        sv_catpvf(out, "{%u}", (unsigned)min);
    else
        sv_catpvf(out, "{%u,%u}", (unsigned)min, (unsigned)max);
}

/* Pattern whitespace must survive verbatim. Under /x, escaping it
 * can turn indentation into literal text or extend a comment past
 * the end of its line. Keep the original line breaks even outside
 * /x, where indentation added by the debugger would have to match. */
static const char *
S_nurex_display_pattern(pTHX_ const char *source, STRLEN len, bool utf8)
{
    PERL_ARGS_ASSERT_NUREX_DISPLAY_PATTERN;

    SV *text = newSVpvs_flags("", SVs_TEMP);
    const U32 flags = PERL_PV_ESCAPE_NOCLEAR | PERL_PV_ESCAPE_NONASCII
                    | (utf8 ? PERL_PV_ESCAPE_UNI : 0);
    const char *end = source + len;
    const char *run = source;
    while (source < end) {
        if (isPRINT_A(UCHARAT(source))) {
            source++;
            continue;
        }
        const STRLEN space = is_PATWS_safe(source, end, utf8);
        if (space) {
            source += space;
            continue;
        }
        sv_catpvn(text, run, source - run);
        const STRLEN bytes = utf8 ? UTF8SKIP(source) : 1;
        pv_escape(text, source, bytes, 0, NULL, flags);
        source += bytes;
        run = source;
    }
    sv_catpvn(text, run, end - run);
    return SvPVX(text);
}

struct nurex_printer {
    const struct nurex_tree *tree;
    SV *out;
    U32 depth;
    bool pretty;
    bool record;
};

/* Start a line at the requested nesting depth. Reuse a newline
 * already present at the end of the preceding text. */
static void
S_nurex_indent(pTHX_ nurex_printer *printer, U32 depth)
{
    PERL_ARGS_ASSERT_NUREX_INDENT;

    SV *out = printer->out;
    if (!SvCUR(out) || SvEND(out)[-1] != '\n')
        sv_catpvs(out, "\n");
    while (depth--)
        sv_catpvs(out, "    ");
}

/* The caller supplies the backslash. Two digits exhaust a byte escape.
 * A Unicode escape needs braces regardless of the character's width. */
static void
S_nurex_print_hex(pTHX_ SV *out, UV cp, bool utf8)
{
    PERL_ARGS_ASSERT_NUREX_PRINT_HEX;

    if (utf8 || cp > U8_MAX)
        sv_catpvf(out, "x{%" UVXf "}", cp);
    else
        sv_catpvf(out, "x%02" UVXf, cp);
}

/* A comment can separate tokens. In extended mode a space will do.
 * Elsewhere keep a lexical boundary with an empty noncapturing group
 * if a number or short hex escape could grow into the following text. */
static void
S_nurex_deparse_span(pTHX_ nurex_printer *printer, U32 from, U32 to)
{
    PERL_ARGS_ASSERT_NUREX_DEPARSE_SPAN;

    const struct nurex_tree *tree = printer->tree;
    SV *out = printer->out;
    const char *source = tree->source;
    assert(from <= to && to <= tree->root->end);
    if (tree->spelling) {
        for (U32 i = from; i < to; ) {
            const U8 kind = tree->spelling[i];
            if (!kind || (!printer->pretty
                          && (kind == NU_QUOTE || kind == NU_QUOTE_XX
                              || kind == NU_LAYOUT_FLAGS))) {
                i++;
                continue;
            }
            sv_catpvn(out, source + from, i - from);
            if (kind == NU_SHORT_HEX) {
                UV cp = 0;
                i++;    /* x */
                while (i < to && tree->spelling[i] == kind) {
                    cp = (cp << 4) + XDIGIT_VALUE(source[i]);
                    i++;
                }
                nurex_print_hex(out, cp, tree->source_utf8);
                from = i;
                continue;
            }
            /* The backslash is already in the output. The parser knows
             * whether \12 names a capture or a character. Delimit its
             * digits even if a rewrite puts another digit next to it. */
            if (kind == NU_REF_DIGITS || kind == NU_OCTAL_DIGITS) {
                if (kind == NU_REF_DIGITS && source[i] == 'g')
                    i++;
                const U32 digits = i;
                while (i < to && tree->spelling[i] == kind)
                    i++;
                sv_catpvn(out, kind == NU_REF_DIGITS ? "g{" : "o{", 2);
                sv_catpvn(out, source + digits, i - digits);
                sv_catpvs(out, "}");
                from = i;
                continue;
            }
            if (kind == NU_LAYOUT_FLAGS) {
                /* Turn (?-x:...) into (?x:...), even inside /xx. Preserve
                 * other modifiers on their original side of the dash. */
                /* Even (?xx-x:...) ends with /x disabled. Replace
                 * every earlier x so the result enables exactly /x. */
                while (i < to && tree->spelling[i] == kind && source[i] != '-') {
                    if (source[i] != 'x')
                        sv_catpvn(out, source + i, 1);
                    i++;
                }
                sv_catpvs(out, "x");
                bool dash = false;
                while (i < to && tree->spelling[i] == kind) {
                    if (source[i] != '-' && source[i] != 'x') {
                        if (!dash)
                            sv_catpvs(out, "-");
                        dash = true;
                        sv_catpvn(out, source + i, 1);
                    }
                    i++;
                }
                from = i;
                continue;
            }
            if (kind == NU_QUOTE || kind == NU_QUOTE_XX || kind == NU_BRACE) {
                if (source[i] == '\\')
                    i++;
                const U8 c = UCHARAT(source + i);
                STRLEN bytes = 1;
                if (c == '\n')
                    sv_catpvs(out, "\\n");
                else if (c == '\t')
                    sv_catpvs(out, "\\t");
                else if (c == '\r')
                    sv_catpvs(out, "\\r");
                else if (c == '\f')
                    sv_catpvs(out, "\\f");
                else if (c == '#' || c == ' ' || c == '{') {
                    sv_catpvs(out, "[");
                    if (kind == NU_QUOTE_XX)
                        sv_catpvs(out, "\\");
                    sv_catpvn(out, source + i, 1);
                    sv_catpvs(out, "]");
                }
                else {
                    const UV cp = tree->source_utf8
                        ? valid_utf8_to_uv((const U8 *)source + i, &bytes) : c;
                    sv_catpvs(out, "\\");
                    nurex_print_hex(out, cp, tree->source_utf8);
                }
                i += bytes;
                from = i;
                continue;
            }
            while (i < to && tree->spelling[i] == kind)
                i++;
            if (kind == NU_X_SPACE) {
                if (SvCUR(out) && !isSPACE_A(UCHARAT(SvEND(out) - 1))
                    && i < tree->root->end && !isSPACE_A(UCHARAT(source + i))
                    && (!printer->pretty || (!strchr("(:|", SvEND(out)[-1])
                                              && !strchr("|)", source[i]))))
                    sv_catpvs(out, " ");
            }
            else if (SvCUR(out) && i < tree->root->end
                     && isXDIGIT_A(UCHARAT(source + i))
                     && (isDIGIT_A(UCHARAT(SvEND(out) - 1))
                         || SvEND(out)[-1] == 'x'))
                sv_catpvs(out, "(?:)");
            from = i;
        }
    }
    sv_catpvn(out, source + from, to - from);
}

/* A class made of the arms of a choice is printed as those arms when its
 * list has more boundaries than this, or is not the same for every
 * subject. */
#define NUREX_PRINTED_BOUNDARIES 64

/* A union has no single source token. Print a finite set or the
 * finite complement of an open-ended set. Hex escapes keep class
 * punctuation and whitespace literal even under /xx. */
static void
S_nurex_print_class(pTHX_ SV *out, SV *set, const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_PRINT_CLASS;

    const UV n = invlist_len_(set);
    if (!n) {
        sv_catpvs(out, "(?!)");
        return;
    }
    const UV *v = invlist_array(set);
    const bool invert = cBOOL(n & 1);
    if (tree->features.folds)
        sv_catpvs(out, "(?-i:");
    sv_catpvs(out, "[");
    if (n == 1 && !v[0])
        sv_catpvs(out, "\\s\\S");
    else if (invert)
        sv_catpvs(out, "^");
    for (UV i = invert ? 0 : 1; i < n; i += 2) {
        const UV lo = i ? v[i-1] : 0;
        if (v[i] == lo)
            continue;
        const UV hi = v[i] - 1;
        for (UV cp = lo; ; cp = hi) {
            if (cp < 256 && isALPHANUMERIC_A(cp)
#ifdef EBCDIC
                && hi - lo <= 1
#endif
               )
                sv_catpvf(out, "%c", (int)cp);
            else {
                sv_catpvs(out, "\\");
                nurex_print_hex(out, cp, tree->source_utf8);
            }
            if (cp == hi)
                break;
            if (hi > lo + 1)
                sv_catpvs(out, "-");
        }
    }
    sv_catpvs(out, "]");
    if (tree->features.folds)
        sv_catpvs(out, ")");
}

/* A splice leaves two views until we rebuild the preorder index. The
 * links give us the new children and bounds. The old index tells us where
 * their spellings came from, including flag changes that have no node of
 * their own. Keep that distinction local to the debugger. */
static bool
S_nurex_deparse_node(pTHX_ nurex_printer *printer, const nurex_node *node,
                     U32 slot)
{
    PERL_ARGS_ASSERT_NUREX_DEPARSE_NODE;

    const struct nurex_tree *tree = printer->tree;
    SV *out = printer->out;
    const char *source = tree->source;
    nurex_node * const *old = tree->nodes;
    const U32 end = node->quantified ? MIN(node->quant_start, node->end)
                                     : node->end;
    U32 pos = node->start;
    const nurex_node *child = node->first_child;
    const U32 depth = printer->depth;
    bool multiline = printer->pretty
        && (!node->up || (node->last_child && node->last_child->prev
                          && node->last_child->prev->kind == NU_SEQUENCE));
    if (printer->pretty && !multiline && node->last_child
        && node->last_child->kind == NU_SEQUENCE)
    {
        /* Give eval atoms in a single arm room before the closing delimiter. */
        for (const nurex_node *atom = node->last_child->first_child; atom; atom = atom->next) {
            if (atom->kind == NU_EVAL) {
                multiline = true;
                break;
            }
        }
    }
    bool previous_arm = false;
    bool after_quote = false;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    const STRLEN rendered_start = printer->record ? SvCUR(out) : 0;
#endif

    /* Several alternatives can be the expansion of a single class.
     * Its spelling already describes all of them. */
    U32 stop = node->after;
    if (node->kind == NU_LITERAL && node->literal_form == NU_LITERAL_BACKREF) {
        const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
        const UV cp = tree->utf8
                    ? utf8_to_uv_or_die(p, p + NUREX_LITERAL(node).match_length, NULL)
                    : *p;
        if (isALPHA_A(cp))
            sv_catpvf(out, "%c", (int)cp);
        else {
            sv_catpvs(out, "\\");
            nurex_print_hex(out, cp, tree->source_utf8);
        }
        pos = end;
    }
    if (node->kind == NU_SET && node->print_arms) {
        sv_catpvs(out, "(?:");
        nurex_deparse_span(printer, NUREX_ARMS_START(node), NUREX_ARMS_END(node));
        sv_catpvs(out, ")");
        pos = end;
    }
    else if (node->kind == NU_SET && NUREX_SET_ID(node) >= tree->source_sets) {
        nurex_print_class(out, tree->classes[NUREX_SET_ID(node)].codepoints, tree);
        pos = end;
    }
    if (node->kind == NU_CHOICE && node->up && child && child->start == pos) {
        child = NULL;
        stop = slot + 1;
    }
    for (U32 i = slot + 1; i < stop; i = old[i]->after) {
        const nurex_node *part = old[i];
        if (part->start < pos || part->end > end)
            return false;
        const bool arm = multiline && child == part && part->kind == NU_SEQUENCE;
        /* Align the first token of each arm. The bar belongs in the
         * left margin so nested choices have a visible common edge. */
        const bool bar = arm && previous_arm && pos < part->start
                      && source[pos] == '|';
        if (bar) {
            nurex_indent(printer, depth);
            sv_catpvs(out, "  ");
        }
        nurex_deparse_span(printer, pos, part->start);
        const bool inline_body = printer->pretty && !multiline && child == part
                              && part->kind == NU_SEQUENCE && part->first_child;
        if (inline_body)
            sv_catpvs(out, " ");
        if (arm) {
            if (bar)
                sv_catpvs(out, " ");
            else
                nurex_indent(printer, depth + 1);
        }
        pos = part->end;

        /* Joining can absorb a whole run including its literal spaces.
         * Give a printed singleton class a gap on each side even when
         * its original leaf no longer has a link in the output tree. */
        if (printer->pretty && node->kind == NU_SEQUENCE && tree->spelling
            && part->start < part->end)
        {
            const U8 mark = tree->spelling[part->start];
            const bool quoted = mark == NU_QUOTE || mark == NU_QUOTE_XX
                             || mark == NU_BRACE;
            if ((quoted || after_quote) && !isSPACE_A(UCHARAT(SvEND(out) - 1)))
                sv_catpvs(out, " ");
            after_quote = quoted;
        }

        /* A common class moved before this choice. Print it once
         * using its original spelling in the first arm. In the input
         * array i is the choice, i + 1 its first sequence and i + 2
         * that sequence's first atom. */
        if (child && child->next == part && part->kind == NU_CHOICE
            && i + 2 < part->after && old[i+2] == child) {
            if (!nurex_deparse_node(printer, child, i + 2))
                return false;
            if (printer->pretty)
                sv_catpvs(out, " ");
            child = part;
        }
        if (!child || child->origin > old[part->after - 1]->origin) {
            if ((part->kind == NU_POSIX || part->kind == NU_SET)
                && part->up != node)
                continue;
            /* A sum consumes the following repeats. A joined literal
             * still contributes its spelling, possibly in a flag scope. */
            if (!part->quantified)
                nurex_deparse_span(printer, part->start, pos);
            continue;
        }
        /* Each discarded repeat wrapper owned one sequence with
         * the promoted test first, possibly followed by empty groups. */
        /* Class folding can reindex before this batch. The parse ID
         * still orders nodes but no longer names an array slot. */
        U32 child_slot = i;
        while (child_slot < part->after && old[child_slot] != child)
            child_slot += 2;
        if (child_slot >= part->after)
            return false;

        /* Separate eval atoms and multi-arm groups from their neighbours.
         * Break only between complete atoms, outside conditional predicates
         * and with each quantifier attached. */
        if (printer->pretty && node->kind == NU_SEQUENCE && child->prev)
        {
            const nurex_node *prev = child->prev;
            if (prev->kind == NU_EVAL || child->kind == NU_EVAL
                || (prev->last_child && prev->last_child->prev)
                || (child->last_child && child->last_child->prev))
                nurex_indent(printer, depth);
            else if (!isSPACE_A(UCHARAT(SvEND(out) - 1)))
                sv_catpvs(out, " ");
        }

        /* Print a joined word directly from the literal pool when it
         * consumes whole siblings and no active syntax intervenes. A
         * partial join across a scope needs the original spellings. */
        if (child == part && child->kind == NU_LITERAL && child->op == EXACT
            && NUREX_LITERAL(child).match_length > NUREX_LITERAL(child).length)
        {
            const char *word = tree->literals + NUREX_OFFSET(child);
            U32 used = 0;
            U32 j = i;
            U32 boundary = part->start;
            while (j < stop && used < NUREX_LITERAL(child).match_length) {
                const nurex_node *piece = old[j];
                if (piece != part && (piece->start != boundary
                                      || !nurex_removed_by_joining(piece)))
                    break;
                const char *p = source + piece->start;
                U32 len = piece->end - piece->start;
                if (piece->absorbed && len > 4 && memEQ(p, "(?:", 3)
                    && p[len-1] == ')')
                {
                    p += 3;
                    len -= 4;
                }
                if (!len || len > NUREX_LITERAL(child).match_length - used
                    || !isALPHA_A(UCHARAT(p)) || memNE(p, word + used, len))
                    break;
                used += len;
                if (used == NUREX_LITERAL(child).match_length)
                    break;
                boundary = piece->end;
                j = piece->after;
            }
            if (used == NUREX_LITERAL(child).match_length) {
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
                if (printer->record && child->origin < tree->debug_rewrite_count
                    && SvCUR(out) + used <= U32_MAX) {
                    struct nurex_debug_rewrite *where = &tree->debug_rewrites[child->origin];
                    if (printer->pretty) {
                        where->pretty_first = (U32)SvCUR(out);
                        where->pretty_last = where->pretty_first + used;
                    } else {
                        where->first = (U32)SvCUR(out);
                        where->last = where->first + used;
                    }
                }
#endif
                sv_catpvn(out, word, used);
                pos = old[j]->end;
                i = j;
                child = child->next;
                continue;
            }
        }

        /* A repeat can move through several one-arm groups. Preserve
         * scoped modifiers around its atom, discarding the old bounds
         * on every wrapper. */
        U32 first = i;
        while (first < child_slot) {
            const nurex_node *last = old[first+2];
            while (last->after < old[first]->after)
                last = old[last->after];
            if (old[first]->start + 3 != old[first+2]->start
                || last->end + 1 != old[first]->quant_start
                || memNE(source + old[first]->start, "(?:", 3))
                break;
            first += 2;
        }
        if (first != i && first == child_slot && part->start
            && isXDIGIT_A(UCHARAT(source + child->start))
            && (isDIGIT_A(UCHARAT(source + part->start - 1))
                || source[part->start - 1] == 'x'))
            first = i;
        if (old[first]->start > child->start)
            return false;
        nurex_deparse_span(printer, old[first]->start, child->start);
        if (arm)
            printer->depth++;
        const bool rendered = nurex_deparse_node(printer, child, child_slot);
        printer->depth = depth;
        if (!rendered)
            return false;
        if (inline_body)
            sv_catpvs(out, " ");
        previous_arm = arm;
        for (U32 j = child_slot; j > first; j -= 2) {
            const nurex_node *last = old[j];
            while (last->after < old[j-2]->after)
                last = old[last->after];
            const U32 from = last->end;
            const U32 to = old[j-2]->quant_start;
            if (from > to)
                return false;
            nurex_deparse_span(printer, from, to);
        }
        child = child->next;
    }
    if (child || pos > end)
        return false;
    if (previous_arm)
        nurex_indent(printer, depth);
    nurex_deparse_span(printer, pos, end);
    if (node->quantified) {
        nurex_print_bounds(out, node->repeat_min, node->repeat_max);
        if (node->quantifier_mode == NU_LAZY)
            sv_catpvs(out, "?");
        else if (node->quantifier_mode == NU_POSSESSIVE || node->auto_possessive)
            sv_catpvs(out, "+");
    }
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (printer->record && node->origin < tree->debug_rewrite_count
        && SvCUR(out) <= U32_MAX && SvCUR(out) > rendered_start)
    {
        struct nurex_debug_rewrite *where = &tree->debug_rewrites[node->origin];
        /* A join rendered around a flag scope may be split across
         * siblings. The first child's output is only one part of it. */
        if (!(where->flags & NU_REWRITE_JOIN)) {
            if (printer->pretty) {
                where->pretty_first = (U32)rendered_start;
                where->pretty_last = (U32)SvCUR(out);
            } else {
                where->first = (U32)rendered_start;
                where->last = (U32)SvCUR(out);
            }
        }
    }
#endif
    return true;
}

/* Print a tree in which some nodes have no text of their own in the
 * source, for the debug log. Text comes from the literal pool, and only
 * the start of a group and nodes without children from the source. */
static void
S_nurex_print_tree(pTHX_ SV *out, const struct nurex_tree *tree,
                   const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_PRINT_TREE;

    const nurex_node *child = node->first_child;
    if (node->kind == NU_LITERAL) {
        const U32 length = NUREX_LITERAL(node).match_length;
        const char *p = tree->literals + NUREX_OFFSET(node);
        const char * const end = p + length;
        const bool group = node->quantified && length != 1;
        if (group)
            sv_catpvs(out, "(?:");
        while (p < end) {
            STRLEN len = 1;
            const UV cp = tree->utf8 ? valid_utf8_to_uv((const U8 *)p, &len)
                                     : UCHARAT(p);
            if (isWORDCHAR_A(cp))
                sv_catpvf(out, "%c", (int)cp);
            else {
                sv_catpvs(out, "\\");
                nurex_print_hex(out, cp, tree->source_utf8);
            }
            p += len;
        }
        if (group)
            sv_catpvs(out, ")");
    }
    else if (node->kind == NU_SET && node->print_arms)
        Perl_sv_catpvf(aTHX_ out, "(?:%.*s)",
                       (int)(NUREX_ARMS_END(node) - NUREX_ARMS_START(node)),
                       tree->source + NUREX_ARMS_START(node));
    else if (node->kind == NU_SET && NUREX_SET_ID(node) >= tree->source_sets)
        nurex_print_class(out, tree->classes[NUREX_SET_ID(node)].codepoints, tree);
    else if (node->kind == NU_SEQUENCE) {
        for (; child; child = child->next)
            nurex_print_tree(out, tree, child);
    }
    else if (child) {
        if (node->kind == NU_CHOICE)
            sv_catpvs(out, "(?:");
        else
            sv_catpvn(out, tree->source + node->start,
                      child->start > node->start ? child->start - node->start : 0);
        for (; child; child = child->next) {
            nurex_print_tree(out, tree, child);
            if (child->next && child->kind == NU_SEQUENCE)
                sv_catpvs(out, "|");
        }
        sv_catpvs(out, ")");
    }
    else {
        const U32 end = node->quantified ? MIN(node->quant_start, node->end)
                                         : node->end;
        sv_catpvn(out, tree->source + node->start, end - node->start);
    }
    if (node->quantified) {
        nurex_print_bounds(out, node->repeat_min, node->repeat_max);
        if (node->quantifier_mode == NU_LAZY)
            sv_catpvs(out, "?");
        else if (node->quantifier_mode == NU_POSSESSIVE || node->auto_possessive)
            sv_catpvs(out, "+");
    }
}

/* Return a mortal pattern string, or NULL if the source spans
 * cannot be combined. Pretty output introduces layout whitespace,
 * so give it a scope in which that whitespace is ignored. */
static SV *
S_nurex_render_pattern(pTHX_ const struct nurex_tree *tree,
                       enum nurex_display mode, bool record)
{
    SV *out = newSVpvs_flags("", SVs_TEMP);
    nurex_printer printer = {
        .tree = tree, .out = out, .pretty = mode == NU_PRETTY, .record = record
    };
    if (printer.pretty) {
        /* (?x:...) cancels an enclosing /xx inside bracket classes. */
        if (tree->outer_xx)
            sv_catpvs(out, "(?xx:");
        else
            sv_catpvs(out, "(?x:");
    }
    if (tree->respelled)
        nurex_print_tree(out, tree, tree->root);
    else if (!nurex_deparse_node(&printer, tree->root, 0))
        return NULL;
    if (printer.pretty)
        sv_catpvs(out, ")");
    if (tree->source_utf8)
        SvUTF8_on(out);
    return out;
}

static SV *
S_nurex_render(pTHX_ const struct nurex_tree *tree, enum nurex_display mode)
{
    PERL_ARGS_ASSERT_NUREX_RENDER;

    return S_nurex_render_pattern(aTHX_ tree, mode, false);
}

/* Write the requested view to the debug log. The preview pairs the
 * original and rewritten forms. The other views print the rendered
 * bytes directly, including any line breaks. */
static void
S_nurex_deparse(pTHX_ const struct nurex_tree *tree, enum nurex_display mode)
{
    PERL_ARGS_ASSERT_NUREX_DEPARSE;

    SV *out = nurex_render(tree, mode);
    if (!out) {
        re_printf("  %s unavailable: overlapping source spans\n",
                  mode == NU_PRETTY ? "Pretty" : "Deparse");
        return;
    }
    if (mode != NU_PREVIEW) {
        re_printf("%s", mode == NU_PRETTY ? "  Pretty:     " : "  Deparsed:   ");
        PerlIO_write(Perl_debug_log, SvPVX(out), SvCUR(out));
        re_printf("\n");
        return;
    }
    const char *pattern = nurex_display_pattern(SvPVX(out), SvCUR(out),
                                                tree->source_utf8);
    re_printf("nurex quantifiers\n  Original:   %s\n",
              nurex_display_pattern(tree->source, tree->root->end,
                                    tree->source_utf8));
    re_printf("  Optimized:  %s\n", pattern);
}
#endif

#include "regcomp_nurex_edges.inc"
#include "regcomp_nurex_fold.inc"

/* The least text that a letter of a folded literal can take, in thirds of a
 * character. A letter that is in a longer fold can take one, as each s of a
 * sharp s does. With 'restricted' (/aa) such a fold has no ASCII letter. */
U32
Perl_nurex_letter_thirds(UV cp, bool restricted)
{
    PERL_ARGS_ASSERT_NUREX_LETTER_THIRDS;

    const U32 letter = nurex_fold_letter(cp);
    if (!restricted)
        return letter == NUREX_FOLD_NO_LETTER ? 3 : 1;
    /* A sharp s folds to two of these there */
    if (cp == LATIN_SMALL_LETTER_LONG_S)
        return 1;
    if (letter == NUREX_FOLD_NO_LETTER || isASCII(cp))
        return 3;
    for (U32 i = 0; i < C_ARRAY_LENGTH(Multi_char_folds); i++) {
        bool found = false, ascii = false;
        for (U32 j = 1; j < C_ARRAY_LENGTH(Multi_char_folds[i]); j++) {
            const U32 other = Multi_char_folds[i][j];
            found |= other == letter;
            ascii |= other != NUREX_FOLD_NO_LETTER
                  && isASCII(Multi_char_fold_letters[other]);
        }
        if (found && !ascii)
            return 1;
    }
    return 3;
}

/* In the /aa table, 's' in the planning mask represents long s. */
static UV
S_nurex_pending_letter(UV letter, bool restricted)
{
    return restricted && letter == 's' ? LATIN_SMALL_LETTER_LONG_S : letter;
}

static bool
S_nurex_aa_folds_to(pTHX_ UV cp, UV letter)
{
    U8 folded[UTF8_MAXBYTES_CASE + 1];
    STRLEN bytes;
    return fold_for_compiling(cp, folded, &bytes,
                              FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII) == letter
        && bytes == UVCHR_SKIP(letter);
}

/* Use the class's written members to find fold letters under /aa. The
 * Unicode inverse folds give candidates, some of which /aa rules out. */
static void
S_nurex_pending_class_letters(pTHX_ const nurex_node *node,
                             const resolved_regclass *set, U32 *letters)
{
    if (node->fold_charset != REGEX_ASCII_MORE_RESTRICTED_CHARSET) {
        nurex_fold_class_letters(node, set, letters);
        return;
    }
    SV * const written = set->folded_letters ? set->folded_letters : set->letters;
    if (!written || !nurex_fold_class_joins(node))
        return;

    for (U32 i = 0; i < MULTI_CHAR_FOLD_LETTERS; i++) {
        const UV key = Multi_char_fold_letters[i];
        const UV letter = S_nurex_pending_letter(key, true);
        if (nurex_letter_thirds(letter, true) != 1)
            continue;
        bool found = invlist_contains_cp_(written, letter);
        U32 from;
        const U32 *rest;
        const Size_t count = inverse_folds_(key, &from, &rest);
        for (Size_t j = 0; j < count && !found; j++) {
            const UV cp = j ? rest[j - 1] : from;
            found = invlist_contains_cp_(written, cp) && S_nurex_aa_folds_to(aTHX_ cp, letter);
        }
        if (found)
            NUREX_FOLD_ADD(letters, i);
    }
}

/* The least text that a node without children takes in a lookbehind, in
 * thirds of a character. 'whole' is what it is if every fold in it is
 * complete, and more is never needed. */
SSize_t
Perl_nurex_fold_thirds(pTHX_ const struct nurex_tree *tree,
                       const nurex_node *node, SSize_t whole)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_THIRDS;

    const U8 *text, *end;
    bool utf8 = tree->utf8;
    bool restricted = false;
    if (node->kind == NU_LITERAL) {
        if (!node->full_fold)
            return whole;
        switch (node->op) {
            case EXACTF:
            case EXACTFU:
            case EXACTFUP:
                break;
            case EXACTFAA:
            case EXACTFAA_NO_TRIE:
                restricted = true;
                break;
            default:
                return whole;
        }
        text = (const U8 *)tree->literals + NUREX_OFFSET(node);
        end = text + NUREX_LITERAL(node).match_length;
    }
    else if (node->kind == NU_WIDE_SEQUENCE) {
        const U8 flags = NUREX_WIDE_SEQUENCE(node).flags;
        if (flags & ~FOLDEQ_UTF8_NOMIX_ASCII)
            return whole;
        restricted = cBOOL(flags);
        text = (const U8 *)SvPVX(NUREX_WIDE_SEQUENCE(node).text);
        end = text + SvCUR(NUREX_WIDE_SEQUENCE(node).text);
        utf8 = true;
    }
    else if (node->kind == NU_CODEPOINT && node->op == FOLDCHAR)
        return MIN(whole, (SSize_t)nurex_letter_thirds(NUREX_TEXT(node).codepoint,
                   node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET));
    else if (node->kind == NU_POSIX || node->kind == NU_CLASS)
        return node->fold_classes ? MIN(whole, 1) : whole;
    else if (node->kind == NU_SET) {
        U32 letters[MULTI_CHAR_FOLD_WORDS] = { 0 };
        resolved_regclass set = tree->classes[NUREX_SET_ID(node)];
        /* The result of a (?[ ]) has no list of letters yet */
        if (!set.letters && !set.folded_letters)
            set.letters = set.codepoints;
        S_nurex_pending_class_letters(aTHX_ node, &set, letters);
        const bool aa = node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET;
        for (U32 i = 0; i < MULTI_CHAR_FOLD_LETTERS; i++) {
            if (NUREX_FOLD_HAS(letters, i)
                && nurex_letter_thirds(S_nurex_pending_letter(Multi_char_fold_letters[i], aa), aa) == 1)
                return MIN(whole, 1);
        }
        return whole;
    }
    else
        return whole;

    SSize_t least = 0;
    while (text < end) {
        STRLEN len = 1;
        const UV cp = utf8 ? valid_utf8_to_uv(text, &len) : *text;
        text += len;
        U8 folded[UTF8_MAXBYTES_CASE + 1];
        STRLEN bytes;
        fold_for_compiling(cp, folded, &bytes, FOLD_FLAGS_FULL
                               | (restricted ? FOLD_FLAGS_NOMIX_ASCII : 0));
        for (const U8 *p = folded; p < folded + bytes; p += UTF8SKIP(p))
            least += nurex_letter_thirds(valid_utf8_to_uv(p, NULL), restricted);
    }
    return MIN(least, whole);
}

#ifdef DEBUGGING
/* re::optimize returns text that can be put next to more letters, and under
 * /i one character can match a letter of each. A class never shares a
 * character and a possessive repeat keeps what it takes, so neither can
 * stand for such a letter in that text, although both can in a program.
 * With 'later' the question is only whether a letter before this one can be
 * in the same character. */
static bool
S_nurex_output_letter(const struct nurex_tree *tree, const nurex_node *node,
                      bool later)
{
    PERL_ARGS_ASSERT_NUREX_OUTPUT_LETTER;

    if (!tree->output)
        return false;
    /* A loop over a letter that gained characters is printed as the
     * letter. */
    if (node->kind == NU_SET)
        return NUREX_SET_ID(node) >= tree->parsed_sets
            && NUREX_SET_ID(node) < tree->source_sets;
    if (node->kind != NU_LITERAL || !NUREX_LITERAL(node).match_length
        || (node->op != EXACTFU && node->op != EXACTFUP && node->op != EXACTF))
        return false;

    const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
    const U8 *end = p + NUREX_LITERAL(node).match_length;
    const U8 *last = tree->utf8 ? utf8_hop_back(end, -1, p) : end - 1;
    const UV from = tree->utf8 ? valid_utf8_to_uv(p, NULL) : *p;
    const UV to = tree->utf8 ? valid_utf8_to_uv(last, NULL) : *last;
    const U32 first = nurex_fold_end_letter(from);
    if (!later)
        return first != NUREX_FOLD_NO_LETTER
            || nurex_fold_end_letter(to) != NUREX_FOLD_NO_LETTER;
    if (first == NUREX_FOLD_NO_LETTER)
        return false;
    for (U32 i = 0; i < MULTI_CHAR_FOLD_LETTERS; i++) {
        if (NUREX_FOLD_HAS(Multi_char_fold_next[i], first))
            return true;
    }
    return false;
}
#  define NUREX_IS_OUTPUT(tree)            ((tree)->output != NULL)
#  define NUREX_OUTPUT_LETTER(tree, node)  nurex_output_letter(tree, node, false)
/* What follows a loop that can be made possessive is known, and no fold has
 * it next to the letter of the loop. Only a letter before the loop can join
 * that. If the loop can match nothing, it can join what follows the loop. */
#  define NUREX_OUTPUT_LOOP(tree, node)                                       \
    (nurex_output_letter(tree, node, true)                                    \
     || (!(node)->repeat_min && (tree)->output_letters))
#else
#  define NUREX_IS_OUTPUT(tree)            false
#  define NUREX_OUTPUT_LETTER(tree, node)  false
#  define NUREX_OUTPUT_LOOP(tree, node)    false
#endif

/* Each inversion list toggles membership at its boundaries. Apply both
 * toggles at a shared boundary before checking for overlap. In particular,
 * [ab] ends exactly where [cd] starts. Neither list needs a temporary
 * complement or intersection. Callers have excluded empty lists.
 *
 * Only characters up to limit count. A subject that is not UTF-8 holds
 * nothing above 255, so an overlap beyond that cannot be met there. */
static bool
S_nurex_disjoint_sets(SV *a, bool a_invert, SV *b, bool b_invert, UV limit)
{
    PERL_ARGS_ASSERT_NUREX_DISJOINT_SETS;

    const UV *left = invlist_array(a);
    const UV *right = invlist_array(b);
    const UV n = invlist_len_(a), m = invlist_len_(b);
    /* \w against \s has some 1,500 boundaries on one side and a dozen
     * on the other. Walk the ranges of the short list and look each
     * one up in the long list. A range overlaps if its first character
     * is a member there, or if the long list starts a range before
     * this one ends. An inverted list has the same boundaries with the
     * ranges between them, and one from zero if it does not list it. */
    if (n > 8 * m || m > 8 * n) {
        const bool swap = n < m;
        SV * const big = swap ? b : a;
        const UV *shorter = swap ? left : right;
        const UV *longer = swap ? right : left;
        const UV count = swap ? n : m, big_count = swap ? m : n;
        const bool short_invert = swap ? a_invert : b_invert;
        const bool big_invert = swap ? b_invert : a_invert;

        for (SSize_t k = short_invert ? -1 : 0; k < (SSize_t)count; k += 2) {
            const UV start = k < 0 ? 0 : shorter[k];
            const bool bounded = k + 1 < (SSize_t)count;
            if (k < 0 && !shorter[0])
                continue;
            if (start > limit)
                break;
            const SSize_t at = invlist_search_(big, start);
            if ((at >= 0 && !(at & 1)) != big_invert)
                return false;
            if (at + 1 < (SSize_t)big_count && longer[at + 1] <= limit
                && (!bounded || longer[at + 1] < shorter[k + 1]))
                return false;
        }
        return true;
    }

    bool in_left = a_invert, in_right = b_invert;
    if (in_left && in_right && left[0] && right[0])
        return false;
    UV i = 0, j = 0;
    while (i < n || j < m) {
        const UV next = i == n ? right[j] : j == m ? left[i]
                                                   : MIN(left[i], right[j]);
        if (next > limit)
            break;
        if (i < n && left[i] == next) {
            in_left = !in_left;
            i++;
        }
        if (j < m && right[j] == next) {
            in_right = !in_right;
            j++;
        }
        if (in_left && in_right)
            return false;
    }
    return true;
}

/* The loop's class and what follows must share no character. When /d
 * gives either of them a second set for a subject that is not UTF-8,
 * the two must be disjoint under that rule as well. */
static bool
S_nurex_disjoint_edge(pTHX_ const nurex_edge *loop, const nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_DISJOINT_EDGE;

    if (edge->nullable)
        return false;
    if (edge->kind != NU_EDGE_POINT && edge->kind != NU_EDGE_SET
        && edge->kind != NU_EDGE_UNION)
        return false;
    const unsigned rules = loop->narrow || edge->narrow ? 2 : 1;
    for (unsigned narrow = 0; narrow < rules; narrow++) {
        SV * const ours = NUREX_EDGE_LIST(loop, narrow);
        const bool ours_invert = NUREX_EDGE_INVERT(loop, narrow);
        if (edge->kind == NU_EDGE_POINT) {
            if (cBOOL(invlist_contains_cp_(ours, edge->point)) != ours_invert)
                return false;
            continue;
        }
        SV * const theirs = NUREX_EDGE_LIST(edge, narrow);
        const bool theirs_invert = NUREX_EDGE_INVERT(edge, narrow);

        /* Two named classes, such as \w and \s, need no walk. The
         * generated table says which pairs share nothing and which lie
         * within one another, and a class is apart from the complement
         * of one that contains it. Only two complements are beyond it:
         * they are apart when the classes cover everything between
         * them, which it does not record. */
        const int ours_class = S_nurex_named_class(aTHX_ ours, narrow);
        const int theirs_class = ours_class < 0
                               ? -1
                               : S_nurex_named_class(aTHX_ theirs, narrow);
        if (theirs_class >= 0 && !(ours_invert && theirs_invert)) {
            const U8 relation = Posix_class_relations[ours_class][theirs_class];
            const U8 apart = ours_invert   ? NUREX_CLASS_HOLDS
                           : theirs_invert ? NUREX_CLASS_WITHIN
                           :                 NUREX_CLASS_APART;
            if (relation & apart)
                continue;
            return false;
        }

        if (!invlist_len_(ours) || !invlist_len_(theirs)
            || !nurex_disjoint_sets(ours, ours_invert, theirs, theirs_invert,
                                    narrow ? U8_MAX : UV_MAX))
            return false;
    }
    return true;
}

/* A character given back must satisfy all three tests. In
 * [ab]+(?=[ac])[bc] each pair overlaps, but no character belongs
 * to all three. Walk the boundaries only if the cheaper pairwise
 * checks failed. No intermediate intersection needs to be stored. */
static bool
S_nurex_disjoint_three(pTHX_ const nurex_edge *loop,
                       const nurex_edge *guard, const nurex_edge *suffix)
{
    PERL_ARGS_ASSERT_NUREX_DISJOINT_THREE;

    if (!NUREX_EDGE_IS_KNOWN(suffix))
        return false;
    if (guard->kind == NU_EDGE_POINT || suffix->kind == NU_EDGE_POINT)
        return nurex_edges_apart(guard, suffix);

    const nurex_edge *edges[] = { loop, guard, suffix };
    const unsigned rules = loop->narrow || guard->narrow || suffix->narrow
                         ? 2 : 1;
    for (unsigned narrow = 0; narrow < rules; narrow++) {
        const UV limit = narrow ? U8_MAX : UV_MAX;
        const UV *cursor[3], *end[3];
        bool inside[3];
        for (unsigned i = 0; i < 3; i++) {
            SV *set = NUREX_EDGE_LIST(edges[i], narrow);
            if (!invlist_len_(set))
                return false;
            cursor[i] = invlist_array(set);
            end[i] = cursor[i] + invlist_len_(set);
            inside[i] = NUREX_EDGE_INVERT(edges[i], narrow);
        }

        /* Apply all toggles at a shared boundary before checking it.
         * The last code point is itself a possible boundary. */
        for (UV cp = 0; ; ) {
            UV next = limit;
            for (unsigned i = 0; i < 3; i++) {
                if (cursor[i] != end[i] && *cursor[i] == cp) {
                    inside[i] = !inside[i];
                    cursor[i]++;
                }
                if (cursor[i] != end[i] && *cursor[i] < next)
                    next = *cursor[i];
            }
            if (inside[0] && inside[1] && inside[2])
                return false;
            if (cp == limit)
                break;
            cp = next;
        }
    }
    return true;
}

#ifndef NUREX_OPTIMIZE_POSSESSIVE
#  define NUREX_OPTIMIZE_POSSESSIVE 1
#endif

/* The characters one turn of a loop can take. Besides a class this
 * describes a single exact character, as in /-+>/, and a dot, which
 * takes anything but a newline unless /s is in force. */
static bool
S_nurex_loop_edge(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                  nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_LOOP_EDGE;

    if (node->kind == NU_SET || node->kind == NU_POSIX)
        return nurex_class_edge(tree, node, edge);

    if (node->kind == NU_CLASS) {
        if (node->op == SANY)
            edge->codepoints = sv_2mortal(add_range_to_invlist_(NULL, 0, UV_MAX));
        else {
            assert(node->op == REG_ANY);
            edge->codepoints = sv_2mortal(add_cp_to_invlist(NULL, '\n'));
            edge->invert = true;
        }
    }
    else if (node->kind == NU_LITERAL
             && (node->op == EXACT || node->op == EXACT_NF))
    {
        const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
        const U32 len = NUREX_LITERAL(node).match_length;
        if (!len || len != (tree->utf8 ? UTF8SKIP(p) : 1))
            return false;
        const UV cp = tree->utf8 ? valid_utf8_to_uv(p, NULL) : *p;
        edge->codepoints = sv_2mortal(add_cp_to_invlist(NULL, cp));
    }
    else {
        /* One ASCII character and whatever folds to it. */
        if (node->kind != NU_LITERAL || NUREX_LITERAL(node).match_length != 1)
            return false;
        edge->codepoints = nurex_folded_first(tree, node);
        if (!edge->codepoints)
            return false;
    }
    edge->kind = NU_EDGE_SET;
    return true;
}

/* Cheap filter before computing the suffix of a loop over one
 * character test. The next node's kind can rule out the optimization,
 * but only the edge analysis can establish that the loop may keep its
 * input. */
static bool
S_nurex_loop_candidate(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_LOOP_CANDIDATE;

    return (node->kind == NU_SET || node->kind == NU_POSIX
            || node->kind == NU_CLASS
            || node->kind == NU_LITERAL)
        && node->quantified
        && node->repeat_max > node->repeat_min
        && node->quantifier_mode != NU_POSSESSIVE
        && (!node->next || node->next->kind == NU_SET
            || node->next->kind == NU_POSIX
            || node->next->kind == NU_CHOICE
            || node->next->kind == NU_LITERAL
            || node->next->kind == NU_CAPTURE
            || node->next->kind == NU_ATOMIC
            || node->next->kind == NU_ASSERTION
            || node->next->kind == NU_ANCHOR
            || node->next->kind == NU_BOUNDARY);
}

/* An arm that can match in only one way from a given position: text,
 * single character tests repeated a fixed number of times or
 * committed, and lookaheads. Such an arm leaves nothing to retry
 * inside it. */
static bool
S_nurex_one_way_arm(pTHX_ const struct nurex_tree *tree, const nurex_node *arm)
{
    PERL_ARGS_ASSERT_NUREX_ONE_WAY_ARM;

    for (const nurex_node *part = arm->first_child; part; part = part->next) {
        if (part->quantified && part->repeat_min != part->repeat_max
            && part->quantifier_mode != NU_POSSESSIVE && !part->auto_possessive)
            return false;
        if (part->kind == NU_LITERAL && !part->quantified
            && (part->op == EXACT || part->op == EXACT_NF)
            && NUREX_LITERAL(part).match_length)
            continue;
        /* A lookahead is not returned to once it has matched. */
        if (part->kind == NU_ASSERTION && !part->quantified
            && (NUREX_ASSERTION(part) == NU_POSITIVE_LOOKAHEAD
                || NUREX_ASSERTION(part) == NU_NEGATIVE_LOOKAHEAD))
            continue;
        nurex_edge edge = { .kind = NU_EDGE_UNKNOWN };
        if (!nurex_loop_edge(tree, part, &edge))
            return false;
    }
    return cBOOL(arm->first_child);
}

/* A loop over a group has only one way to read the text when, as in
 * /(?:ab|c)+;/, each arm matches in one way, no character starts two
 * arms, and none that starts an arm can start what follows. Giving
 * an iteration back leaves the match in front of a character that
 * starts an arm, where neither another arm nor the exit can succeed.
 * 'guards' are lookaheads the exit must pass first, any of which can
 * rule a character out as well.
 *
 * Such a loop could be made possessive, but that is not a gain. The
 * matcher remembers where a plain group loop has failed and does not
 * try those positions again from a later start, and an atomic group
 * around the loop loses that. */
static bool
S_nurex_one_way_loop(pTHX_ const struct nurex_tree *tree,
                     const nurex_node *group, const nurex_edge *suffix,
                     const nurex_edge *guards, unsigned guarded)
{
    PERL_ARGS_ASSERT_NUREX_ONE_WAY_LOOP;

    /* Only the end of the string can follow. */
    const bool at_end = suffix->kind == NU_EDGE_EMPTY && !suffix->nullable;
    const bool known = NUREX_EDGE_IS_KNOWN(suffix);
    nurex_edge seen[8];
    unsigned count = 0;

    for (const nurex_node *arm = group->first_child; arm; arm = arm->next) {
        if (count == C_ARRAY_LENGTH(seen) || !nurex_one_way_arm(tree, arm))
            return false;
        const nurex_edge entry = nurex_edge_of(tree, arm, NU_EDGE_FOLDS, 0);
        if (!NUREX_EDGE_IS_KNOWN(&entry))
            return false;

        bool leaves = at_end || (known && nurex_edges_apart(&entry, suffix));
        for (unsigned i = 0; !leaves && i < guarded; i++)
            leaves = nurex_edges_apart(&entry, &guards[i]);
        if (!leaves)
            return false;

        for (unsigned i = 0; i < count; i++) {
            if (!nurex_edges_apart(&entry, &seen[i]))
                return false;
        }
        seen[count++] = entry;
    }
    return count > 0;
}

/* A loop that never returns to an earlier iteration takes, at each
 * position, the first arm that matches. That holds for a possessive
 * loop and for one whose text can be read in only one way. An arm
 * that is one character test can then take the whole run of such
 * characters at once, as long as no arm before it could have started
 * at one of them. /"(?:[^"\\]|\\.)*"/ becomes /"(?:[^"\\]++|\\.)*"/,
 * which crosses a run of ordinary characters in one step instead of
 * one iteration each.
 *
 * The run counts as one iteration, so the loop must not need more
 * than one, and a capture around the arms would hold the run. */
static bool
S_nurex_run_arms(pTHX_ const struct nurex_tree *tree, const nurex_node *group)
{
    PERL_ARGS_ASSERT_NUREX_RUN_ARMS;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    nurex_edge seen[8];
    unsigned count = 0;
    bool changed = false;

    for (const nurex_node *arm = group->first_child; arm; arm = arm->next) {
        const nurex_edge entry = nurex_edge_of(tree, arm, NU_EDGE_FOLDS, 0);
        nurex_node *test = arm->first_child;
        nurex_edge run = { .kind = NU_EDGE_UNKNOWN };

        if (test && !test->next && !test->quantified
            && !NUREX_OUTPUT_LETTER(tree, test)
            && NUREX_EDGE_IS_KNOWN(&entry)
            && nurex_loop_edge(tree, test, &run))
        {
            bool first = true;
            for (unsigned i = 0; first && i < count; i++)
                first = nurex_edges_apart(&entry, &seen[i]);
            if (first) {
                DEBUG_OPTIMISE_MORE_r(re_printf(
                    "  parse #%u takes a run in each turn of loop #%u\n",
                    (unsigned)test->origin, (unsigned)group->origin));
                test->quantified = true;
                test->repeat_min = 1;
                test->repeat_max = REG_INFTY;
                test->quantifier_mode = NU_GREEDY;
                test->auto_possessive = true;
                changed = true;
                NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u takes a run in each turn of loop #%u",
                                      (unsigned)test->origin, (unsigned)group->origin));
            }
        }

        /* Later arms have to be compared with this one. */
        if (!arm->next)
            break;
        if (count == C_ARRAY_LENGTH(seen) || !NUREX_EDGE_IS_KNOWN(&entry))
            break;
        seen[count++] = entry;
    }
    return changed;
}

/* An arm that is a run of one character test, as in
 * /"(?:[^"\\]+|\\.)*"/, can be given back a character at a time, and
 * the loop can then start the same arm again in the middle of the
 * run. Every such split reads the same text, and a string with no
 * closing quote makes the matcher try them all.
 *
 * When no character of the run can start another arm or what follows
 * the loop, a position inside the run offers nothing but the rest of
 * the run. The caller has ruled out code that can observe distinct
 * splits. Mark this run for the matcher, which still has to check for
 * a postponed caller. 'guards' are lookaheads the exit must pass first.
 *
 * One iteration then takes what several could have, so the loop must
 * not need more than one. A lazy run is left alone: its first path
 * takes one character in each iteration, which a capture shows. */
static bool
S_nurex_commit_arm_runs(pTHX_ const struct nurex_tree *tree,
                        const nurex_node *group, const nurex_edge *suffix,
                        const nurex_edge *guards, unsigned guarded)
{
    PERL_ARGS_ASSERT_NUREX_COMMIT_ARM_RUNS;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    /* Only the end of the string can follow. */
    const bool at_end = suffix->kind == NU_EDGE_EMPTY && !suffix->nullable;
    const bool known = NUREX_EDGE_IS_KNOWN(suffix);
    nurex_edge entries[8];
    unsigned count = 0;

    for (const nurex_node *arm = group->first_child; arm; arm = arm->next) {
        if (count == C_ARRAY_LENGTH(entries))
            return false;
        entries[count] = nurex_edge_of(tree, arm, NU_EDGE_FOLDS, 0);
        if (!NUREX_EDGE_IS_KNOWN(&entries[count]))
            return false;
        count++;
    }

    bool changed = false;
    unsigned at = 0;
    for (const nurex_node *arm = group->first_child; arm; arm = arm->next, at++) {
        nurex_node *run = arm->first_child;
        if (!run || run->next || !run->quantified
            || run->repeat_min != 1 || run->repeat_max != REG_INFTY
            || run->quantifier_mode != NU_GREEDY || run->auto_possessive
            || run->local_possessive || !nurex_repeat_rewrite_atom(tree, run))
            continue;

        bool leaves = at_end || (known && nurex_edges_apart(&entries[at], suffix));
        for (unsigned i = 0; !leaves && i < guarded; i++)
            leaves = nurex_edges_apart(&entries[at], &guards[i]);

        bool alone = leaves;
        for (unsigned i = 0; alone && i < count; i++)
            alone = i == at || nurex_edges_apart(&entries[at], &entries[i]);
        if (!alone)
            continue;

        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u can keep its run in loop #%u\n",
            (unsigned)run->origin, (unsigned)group->origin));
        run->local_possessive = true;
        changed = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u can keep its run in loop #%u",
                              (unsigned)run->origin, (unsigned)group->origin));
    }
    return changed;
}

/* Whether anything can follow the end of a sequence once it has
 * matched. After the pattern something can, when (??{ ... }) runs it,
 * so that end only marks a loop for the engine to judge. */
enum { NU_NOT_FINAL, NU_FINAL_PATTERN, NU_FINAL_BODY };

/* True if every arm of the group has to take a character. */
static bool
S_nurex_arms_consume(pTHX_ const struct nurex_tree *tree, const nurex_node *group)
{
    PERL_ARGS_ASSERT_NUREX_ARMS_CONSUME;

    for (const nurex_node *arm = group->first_child; arm; arm = arm->next) {
        const nurex_edge entry = nurex_edge_of(tree, arm, NU_EDGE_FOLDS, 0);
        if (!NUREX_EDGE_IS_KNOWN(&entry) || entry.nullable)
            return false;
    }
    return true;
}

/* A group whose loops can be judged by what follows the group. What
 * follows a capture is fixed only while nothing calls it, since a call
 * such as (?1) continues with whatever follows the call. */
#define NUREX_OPEN_GROUP(tree, node)                                          \
    ((node)->kind == NU_CHOICE                                                \
     || ((node)->kind == NU_CAPTURE && !(tree)->features.calls))

/* Read each candidate sequence from right to left. At a loop the
 * accumulator describes the suffix after the loop. Prepending a
 * mandatory atom replaces that summary. An optional one adds its
 * characters and leaves the suffix's empty path unchanged.
 *
 * A positive lookahead consumes nothing, so the suffix stays as it is.
 * A character given back still has to pass it, and 'guard' holds what
 * the lookahead must see for as long as only tests of the position lie
 * between it and the loop. A loop commits when it is disjoint from
 * either. In /\d+(?=\w)-/ that is the suffix, in /\d+(?=px)/ the
 * guard. Lookaheads in a row all count, as in /\s*(?!\d)(?=\w)/, up
 * to eight; of more, the eight nearest the loop are kept. 'beyond' holds
 * the guards in force after the enclosing group. */
static bool
S_nurex_possessify_arm(pTHX_ const struct nurex_tree *tree,
                       const nurex_node *seq, const nurex_edge *following,
                       const nurex_edge *beyond, unsigned beyond_count,
                       const nurex_node *outside, unsigned depth,
                       U8 final)
{
    PERL_ARGS_ASSERT_NUREX_POSSESSIFY_ARM;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    bool changed = false;
    nurex_node *first = seq->first_child;
    while (first && !NUREX_OPEN_GROUP(tree, first)
           && !nurex_loop_candidate(first))
        first = first->next;
    if (!first)
        return false;

    ENTER;
    SAVETMPS;
    /* The parent owns any union. Treat it as a borrowed class so an
     * optional atom extends a private copy, leaving sibling arms alone. */
    nurex_edge suffix = *following;
    if (suffix.kind == NU_EDGE_UNION)
        suffix.kind = NU_EDGE_SET;
    nurex_edge guards[8];
    unsigned guarded = 0;
    assert(beyond_count <= C_ARRAY_LENGTH(guards));
    while (guarded < beyond_count) {
        guards[guarded] = beyond[guarded];
        guarded++;
    }
    for (nurex_node *part = seq->last_child; part; part = part->prev, final = NU_NOT_FINAL) {
        if (NUREX_OPEN_GROUP(tree, part) && depth < 64) {
            nurex_edge next = suffix;
            /* In /(a*)*c/ a restart can only read more of the same
             * run. If the exit rejects 'a', every successful split
             * ends where the first greedy iteration stopped. Keep
             * that first path, including its final empty capture.
             * A later split can change the capture or repeat an
             * observable action, so exclude both before using the
             * exit alone to judge the inner star. */
            const nurex_node *arm0 = part->first_child;
            const nurex_node *run = arm0 ? arm0->first_child : NULL;
            const bool same_run = tree->can_retry_capture
                && part->kind == NU_CAPTURE && !part->clear_captures
                && part->quantifier_mode == NU_GREEDY
                && part->repeat_max == REG_INFTY && part->repeat_min <= 1
                && run && !arm0->next && !run->next
                && run->quantifier_mode == NU_GREEDY
                && !run->repeat_min && run->repeat_max == REG_INFTY
                && nurex_loop_candidate(run);
            const unsigned inner = (part->repeat_max <= 1 || same_run)
                                   && part->quantifier_mode != NU_POSSESSIVE
                                 ? guarded : 0;
            if (part->quantifier_mode == NU_POSSESSIVE) {
                /* The group commits before the exit test runs. */
                next.kind = NU_EDGE_UNKNOWN;
                next.nullable = true;
            }
            else if (part->repeat_max > 1 && !same_run && !suffix.nullable) {
                /* An empty iteration leaves the same character at
                 * the split. Even if the progress check forces an
                 * exit, the first consuming test still comes from
                 * either the body or the mandatory suffix. Merge
                 * their characters, keeping the suffix's nullability. */
                nurex_edge restart = { .kind = NU_EDGE_EMPTY };
                for (const nurex_node *arm = part->first_child; arm; arm = arm->next) {
                    const nurex_node *entry_node = arm;
                    const nurex_node *capture = arm->first_child;
                    if (tree->can_retry_capture && capture
                        && capture->kind == NU_CAPTURE && !capture->quantified)
                    {
                        /* In /(?:([a-z]+) ?)+;/ a space given back
                         * cannot start another word. Opening its capture
                         * on that failed retry has no observable effect. */
                        const nurex_node *body = capture->first_child;
                        const nurex_node *atom = body ? body->first_child : NULL;
                        if (atom && !body->next && atom->repeat_min
                            && (atom->kind == NU_SET || atom->kind == NU_POSIX)
                            && nurex_repeat_rewrite_atom(tree, atom))
                            entry_node = atom;
                    }
                    const nurex_edge entry = nurex_edge_of(tree, entry_node,
                                                           NU_EDGE_FOLDS, 0);
                    nurex_merge_edges(&restart, &entry);
                }
                nurex_merge_edges(&restart, &suffix);
                next = restart;
                DEBUG_OPTIMISE_MORE_r(re_printf(
                    "  parse #%u checking both repeat entry and exit\n",
                    (unsigned)part->origin));
            }
            for (const nurex_node *arm = part->first_child; arm; arm = arm->next) {
                assert(arm->kind == NU_SEQUENCE);
                changed |= nurex_possessify_arm(tree, arm, &next, guards, inner,
                                                part->next ? part->next : outside,
                                                depth + 1,
                                                !part->quantified
                                                || part->repeat_max <= 1
                                                ? final : NU_NOT_FINAL);
            }
            /* A capture holds its last iteration, which is the whole
             * run on the first path either way. */
            if (part->quantified && part->repeat_max == REG_INFTY
                && part->repeat_min <= 1
                && part->quantifier_mode != NU_POSSESSIVE
                && tree->can_retry_capture)
                changed |= nurex_commit_arm_runs(tree, part, &suffix, guards,
                                                 guarded);
            /* The loops inside have been judged, so an arm that ends
             * in one can now count as matching in one way. Record a
             * loop that never gives an iteration back for the emitter.
             * Where nothing follows, a greedy loop is one: its first
             * path takes every iteration it can and then matches. At
             * the end of the pattern only an iteration that took
             * nothing could leave the match too short for the caller.
             * A loop that needs two iterations can fail on that path
             * and match on another, as /(?:ab|[a-c]){2,}/ does on "ab".
             * A possessive loop commits only once it has its minimum,
             * so one that needs two iterations must have one way to
             * read the text. Its exit cannot fail, which leaves only
             * the arms to judge. */
            bool one_way = false;
            bool at_body_end = false;
            if (part->kind == NU_CHOICE && part->quantified
                && part->repeat_max > 1 && part->quantifier_mode != NU_LAZY)
            {
                const nurex_edge no_exit = { .kind = NU_EDGE_EMPTY };
                const bool possessive = part->quantifier_mode == NU_POSSESSIVE;
                one_way = (possessive && part->repeat_min <= 1)
                    || nurex_one_way_loop(tree, part,
                                          possessive ? &no_exit : &suffix,
                                          guards, possessive ? 0 : guarded);
                if (one_way)
                    part->keeps_turns = true;
                else if (!possessive && final && part->repeat_min <= 1
                         && nurex_arms_consume(tree, part))
                {
                    part->keeps_turns = true;
                    at_body_end = final == NU_FINAL_BODY;
                    part->keeps_at_end = !at_body_end;
                }
            }
            if (part->kind == NU_CHOICE && part->quantified
                && part->repeat_max == REG_INFTY && part->repeat_min <= 1)
            {

                /* The proof costs more than this filter. Look first
                 * for an arm that could become a run. */
                const nurex_node *arm = part->first_child;
                while (arm && !(arm->first_child && !arm->first_child->next
                                && !arm->first_child->quantified
                                && (arm->first_child->kind == NU_SET
                                    || arm->first_child->kind == NU_POSIX
                                    || arm->first_child->kind == NU_CLASS
                                    || arm->first_child->kind == NU_LITERAL)))
                    arm = arm->next;
                if (arm && (part->quantifier_mode == NU_POSSESSIVE
                            || one_way || at_body_end
                            || (part->quantifier_mode == NU_LAZY
                                && nurex_one_way_loop(tree, part, &suffix,
                                                      guards, guarded))))
                    changed |= nurex_run_arms(tree, part);
            }
        }
        nurex_edge loop = { .kind = NU_EDGE_UNKNOWN };
        bool commit = false;
        /* An empty suffix that is not nullable needs the end of the
         * string on every path, as before \z. No character given back
         * can be that. */
        if (nurex_loop_candidate(part) && !NUREX_OUTPUT_LOOP(tree, part)
            && nurex_loop_edge(tree, part, &loop))
        {
            commit = (suffix.kind == NU_EDGE_EMPTY && !suffix.nullable)
                  || nurex_disjoint_edge(&loop, &suffix);
            for (unsigned i = 0; !commit && i < guarded; i++)
                commit = nurex_disjoint_edge(&loop, &guards[i])
                      || nurex_disjoint_three(&loop, &guards[i], &suffix);
            /* A greedy loop that ends a lookahead or an atomic group
             * is never returned to once it has matched. */
            if (final == NU_FINAL_BODY && part->quantifier_mode == NU_GREEDY)
                commit = true;
        }
        if (commit) {
            /* A lazy loop visits the same doomed splits on the way up.
             * Commit the maximum, not the minimum. */
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  parse #%u %sbecomes possessive (disjoint from required continuation at #%u)\n",
                (unsigned)part->origin,
                part->quantifier_mode == NU_LAZY ? "lazy loop " : "",
                (unsigned)(part->next ? part->next
                           : outside ? outside : part)->origin));
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
            /* Name the test that allowed it, in the order tried above. */
            const char *const why
                = suffix.kind == NU_EDGE_EMPTY && !suffix.nullable
                    ? "only the end of the string may follow it"
                : nurex_disjoint_edge(&loop, &suffix)
                    ? "what follows cannot start with a character it matched"
                : final == NU_FINAL_BODY && part->quantifier_mode == NU_GREEDY
                    ? "nothing returns to the end of its group"
                    : "a lookahead after it rejects every character it matched";
#endif
            part->quantifier_mode = NU_GREEDY;
            part->auto_possessive = true;
            changed = true;
            NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u becomes possessive, since %s",
                                  (unsigned)part->origin, why));
        }
        if (part == first)
            break;
        /* A lookaround that does more than test runs before the guards
         * after it can fail. */
        if (part->has_effect)
            guarded = 0;
        if (part->kind == NU_ASSERTION && !part->quantified
            && NUREX_ASSERTION(part) == NU_POSITIVE_LOOKAHEAD
            && part->first_child && !part->first_child->next)
        {
            const nurex_edge body = nurex_edge_of(tree, part->first_child,
                                                  NU_EDGE_THROUGH | NU_EDGE_ENDS
                                                  | NU_EDGE_FOLDS, 0);
            if (NUREX_EDGE_IS_KNOWN(&body)) {
                if (guarded == C_ARRAY_LENGTH(guards)) {
                    guarded--;
                    Move(guards + 1, guards, guarded, nurex_edge);
                }
                guards[guarded++] = body;
            }
        }
        else if (part->kind == NU_ASSERTION && !part->quantified
                 && NUREX_ASSERTION(part) == NU_NEGATIVE_LOOKAHEAD)
        {
            /* (?!C) with one test of one character passes exactly the
             * characters outside C. Anything longer can also fail
             * after its first character, which says nothing here. The
             * set must be exact to be complemented, so nothing that
             * folds is accepted. */
            nurex_edge only = { .kind = NU_EDGE_UNKNOWN };
            if (nurex_single_test(tree, part, &only)) {
                if (only.kind == NU_EDGE_POINT) {
                    only.codepoints = sv_2mortal(
                        add_cp_to_invlist(NULL, only.point));
                    only.kind = NU_EDGE_SET;
                }
                only.invert = !only.invert;
                only.narrow_invert = !only.narrow_invert;
                if (guarded == C_ARRAY_LENGTH(guards)) {
                    guarded--;
                    Move(guards + 1, guards, guarded, nurex_edge);
                }
                guards[guarded++] = only;
            }
        }
        else if (part->kind != NU_ASSERTION && part->kind != NU_ANCHOR
                 && part->kind != NU_BOUNDARY)
            guarded = 0;
        /* Only the character consumed next matters here, so a capture
         * counts as its contents and a test of the position as nothing.
         * A character given back is not the end of the string, and is
         * a newline if $ is to hold in front of it. */
        const nurex_edge edge = nurex_edge_of(tree, part,
                                              NU_EDGE_THROUGH | NU_EDGE_ENDS
                                              | NU_EDGE_FOLDS, 0);
        if (edge.nullable)
            nurex_merge_edges(&suffix, &edge);
        else
            suffix = edge;
    }
    FREETMPS;
    LEAVE;
    return changed;
}

#ifndef NUREX_OPTIMIZE_TERMINAL_RUN
#  define NUREX_OPTIMIZE_TERMINAL_RUN 1
#endif

/* In /[ab]+[ac]*\z/ the two runs can share characters, so the rule
 * above does not apply. The first run can still keep everything it
 * takes. Suppose some shorter first run lets the match reach the end.
 * Then every character after that split is in the second class, and
 * the tail of them after the greedy split is too. That tail is no
 * longer, so it fits any maximum the second run has. The greedy split
 * therefore works whenever any split does, and it leaves the match at
 * the same place with the same captures. Giving characters back can
 * only repeat a failure.
 *
 * With a positive minimum, stop the first run early enough to leave
 * that many characters. /[ab]+[ac]{2,}\z/ on "aaa" needs two left.
 * The same suffix argument holds up to that limit. Only the matcher
 * knows the limit, so printing an ordinary ++ would change the match.
 * The anchor must be the absolute end, as
 * $ and \Z also accept before a final newline. A lazy first run picks
 * the shortest split, which is a different match. */
static bool
S_nurex_possessify_terminal(pTHX_ const struct nurex_tree *tree,
                            const nurex_node *seq)
{
    PERL_ARGS_ASSERT_NUREX_POSSESSIFY_TERMINAL;

    const nurex_node *end = seq->last_child;
    if (!end || end->kind != NU_ANCHOR || end->op != EOS)
        return false;
    const nurex_node *tail = end->prev;
    if (!tail || tail->kind != NU_SET || !tail->quantified
        || !tail->repeat_max
        || !nurex_repeat_rewrite_atom(tree, tail))
        return false;
    /* Read the minimum from the next instruction. A lazy loop starts
     * with MINMOD and {1} has no loop instruction at all. */
    if (tail->repeat_min && (tail->quantifier_mode == NU_LAZY
                             || tail->repeat_max == 1))
        return false;
    nurex_node *run = tail->prev;
    if (!run || run->kind != NU_SET || !run->quantified
        || run->repeat_max != REG_INFTY || run->repeat_min == REG_INFTY
        || run->quantifier_mode != NU_GREEDY || run->auto_possessive
        || !nurex_repeat_rewrite_atom(tree, run))
        return false;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    if (tail->repeat_min) {
        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u reserves %u characters for terminal run #%u\n",
            (unsigned)run->origin, (unsigned)tail->repeat_min,
            (unsigned)tail->origin));
        run->reserve_tail = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u reserves %u characters for terminal run #%u",
                              (unsigned)run->origin, (unsigned)tail->repeat_min,
                              (unsigned)tail->origin));
        return true;
    }
    DEBUG_OPTIMISE_MORE_r(re_printf(
        "  parse #%u becomes possessive (only its greedy split can reach the end through #%u)\n",
        (unsigned)run->origin, (unsigned)tail->origin));
    run->auto_possessive = true;
    NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u becomes possessive before terminal run #%u",
                          (unsigned)run->origin, (unsigned)tail->origin));
    return true;
}

/* The arms of a plain group or an uncalled capture are reached from
 * the sequence that holds the group, with what follows it. Any other
 * sequence starts a fresh analysis. */
static bool
S_nurex_possessify(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_POSSESSIFY;

    tree->can_retry_capture = tree->features.group_repeat
        && !tree->features.references && !tree->features.calls
        && nurex_can_merge_retries(tree);
    const nurex_edge empty = { .kind = NU_EDGE_EMPTY, .nullable = true };
    bool changed = false;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *seq = tree->nodes[i];
        if (seq->kind != NU_SEQUENCE)
            continue;
        if (NUREX_OPTIMIZE_TERMINAL_RUN)
            changed |= nurex_possessify_terminal(tree, seq);
        const nurex_node *group = seq->up;
        if (group && NUREX_OPEN_GROUP(tree, group)
            && group->up && group->up->kind == NU_SEQUENCE)
            continue;
        /* Nothing follows the end of the pattern unless something
         * calls it, and nothing ever follows the end of a lookahead
         * or an atomic group. A lookbehind has to end where it was
         * asked. */
        U8 final = NU_NOT_FINAL;
        if (seq == tree->root || seq->up == tree->root)
            final = tree->features.calls ? NU_NOT_FINAL : NU_FINAL_PATTERN;
        else if (seq->up->kind == NU_ATOMIC
                 || (seq->up->kind == NU_ASSERTION
                     && (NUREX_ASSERTION(seq->up) == NU_POSITIVE_LOOKAHEAD
                         || NUREX_ASSERTION(seq->up) == NU_NEGATIVE_LOOKAHEAD)))
            final = NU_FINAL_BODY;
        changed |= nurex_possessify_arm(tree, seq, &empty, NULL, 0, NULL, 0,
                                        final);
    }
    return changed;
}

/* The source spans still refer to the input index here. Render before
 * reindexing, including when no structural rewrite was necessary. */
static void
S_nurex_show_rewrite(pTHX_ const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_SHOW_REWRITE;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (tree->rewrite_text) {
        SV *text = S_nurex_render_pattern(aTHX_ tree, NU_DEPARSE, true);
        if (text)
            sv_setsv(tree->rewrite_text, text);
        text = S_nurex_render_pattern(aTHX_ tree, NU_PRETTY, true);
        if (text)
            sv_setsv(tree->pretty_text, text);
    }
#endif
#ifdef DEBUGGING
    if (tree->output) {
        SV *text = nurex_render(tree, NU_DEPARSE);
        if (!text)
            croak("re::optimize cannot represent overlapping source spans");
        /* A rewrite can remove the only reason /d used Unicode rules.
         * The printer copied source bytes, so convert any Latin-1
         * literals as well as marking the result UTF-8. */
        if (tree->promote_unicode && !tree->source_utf8 && !IN_BYTES)
            sv_utf8_upgrade(text);
        sv_setsv(tree->output, text);
    }
#else
    PERL_UNUSED_ARG(tree);
#endif
    DEBUG_TEST_r(nurex_dump_edges(tree));
    DEBUG_DEPARSE_r(nurex_deparse(tree, NU_DEPARSE));
    DEBUG_PRETTY_r(nurex_deparse(tree, NU_PRETTY));
}

#ifndef NUREX_OPTIMIZE_CONSTANT_BACKREFS
#  define NUREX_OPTIMIZE_CONSTANT_BACKREFS 1
#endif

/* In (a)\1+ the reference can use the single-character loop. Keep the
 * capture itself. Requiring it immediately before the reference proves
 * it participated and nothing has since changed the buffer. */
static void
S_nurex_constant_backrefs(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_CONSTANT_BACKREFS;

    struct nurex_tree *tree = pRExC_state->nurex;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    bool checked_retries = false;
    for (U32 i = 3; i < tree->count; i++) {
        nurex_node *ref = tree->nodes[i];
        if (!ref->quantified || ref->repeat_max < 2
            || !nurex_plain_backref(tree, ref))
            continue;
        const nurex_node *group = ref->prev;
        if (!group || group->kind != NU_CAPTURE || group->quantified
            || NUREX_CAPTURE_ID(group) != NUREX_REF(ref).target)
            continue;
        const nurex_node *arm = group->first_child;
        if (!arm || arm->next || arm->kind != NU_SEQUENCE)
            continue;
        const nurex_node *atom = arm->first_child;
        if (!atom || atom->next || atom->quantified || atom->kind != NU_LITERAL
            || !nurex_exact_character(tree, atom))
            continue;
        /* A simple loop can look past a code block to the next
         * literal and skip retries that would have run the block. */
        if (!checked_retries) {
            if (!nurex_can_merge_retries(tree))
                return;
            checked_retries = true;
        }
        DEBUG_OPTIMISE_r(re_printf(
            "  repeat the character from capture %u at node #%u\n",
            (unsigned)NUREX_CAPTURE_ID(group), (unsigned)i));
        ref->kind = NU_LITERAL;
        ref->op = EXACT;
        ref->literal_form = NU_LITERAL_BACKREF;
        NUREX_LITERAL(ref) = NUREX_LITERAL(atom);
        NUREX_AST_EDIT(tree, (aTHX_ tree, "backreference #%u repeats the character of capture $%u",
                              (unsigned)ref->origin, (unsigned)NUREX_CAPTURE_ID(group)));
    }
}

#ifndef NUREX_OPTIMIZE_FACTOR_PREFIXES
#  define NUREX_OPTIMIZE_FACTOR_PREFIXES 1
#endif

/* A fixed count ends at the same position in every arm. For a variable
 * count require every word to start outside the class. Then shortening
 * the run cannot uncover a word, so sharing it preserves arm order. */
static bool
S_nurex_factor_prefixes(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_FACTOR_PREFIXES;

    struct nurex_tree *tree = pRExC_state->nurex;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    bool changed = false;
    for (U32 i = 1; i < tree->count; i++) {
        nurex_node *group = tree->nodes[i];
        if (group->kind != NU_CHOICE || group->quantified || !group->up
            || group->up->kind != NU_SEQUENCE || group->absorbed)
            continue;
        nurex_node *arm = group->first_child;
        if (!arm || !arm->next || !arm->next->next)
            continue;
        nurex_node *prefix = arm->first_child;
        if (!prefix || (prefix->kind != NU_SET && prefix->kind != NU_POSIX)
            || !prefix->repeat_min || prefix->repeat_max < prefix->repeat_min
            || prefix->quantifier_mode != NU_GREEDY
            || !nurex_repeat_rewrite_atom(tree, prefix)
            /* The first spelling will move outside the group. */
            || prefix->start != group->start + 3
            || memNE(RExC_start + group->start, "(?:", 3))
            continue;

        const bool variable = prefix->repeat_min != prefix->repeat_max;
        nurex_edge loop = { 0 };
        if (variable && !nurex_class_edge(tree, prefix, &loop))
            continue;
        for (; arm; arm = arm->next) {
            const nurex_node *head = arm->first_child;
            if (!head || head->repeat_min != prefix->repeat_min
                || head->repeat_max != prefix->repeat_max
                || head->quantifier_mode != NU_GREEDY
                || !nurex_same_repeat_atom(tree, prefix, head))
                break;
            const nurex_node *word = head->next;
            if (!word || word->next || word->kind != NU_LITERAL
                || word->op != EXACT || word->quantified
                || !NUREX_LITERAL(word).match_length)
                break;
            if (variable) {
                const nurex_edge edge = nurex_edge_of(tree, word, 0, 0);
                if (!nurex_disjoint_edge(&loop, &edge))
                    break;
            }
        }
        if (arm)
            continue;
        if (!changed && !nurex_can_merge_retries(tree))
            return false;
        if (NUREX_OPTIMIZE_POSSESSIVE && variable)
            prefix->auto_possessive = true;
        for (arm = group->first_child; arm; arm = arm->next)
            nurex_detach(arm->first_child);
        prefix->up = group->up;
        prefix->prev = group->prev;
        if (prefix->prev)
            prefix->prev->next = prefix;
        else
            prefix->up->first_child = prefix;
        prefix->next = group;
        group->prev = prefix;
        changed = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "factor #%u out of the arms of #%u",
                              (unsigned)prefix->origin, (unsigned)group->origin));
        DEBUG_OPTIMISE_r(re_printf("  factor common class at byte %u\n",
                                   (unsigned)group->start));
    }
    return changed;
}

/* Apply disjoint plans against the input index. A product promotes a
 * descendant, a sum keeps its first atom, and a join drops consumed
 * subtrees. Factor prefixes once those edits are complete. */
static void
S_nurex_rewrite_tree(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_REWRITE_TREE;

    struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node * const *old = tree->nodes;
    const U32 old_count = tree->count;
    nurex_repeat_rewrite *repeats = tree->features.group_repeat
                                ? nurex_plan_repeat_rewrites(tree) : NULL;
    const bool try_gaps = NUREX_OPTIMIZE_REPEAT_GAPS
                       && tree->features.group_repeat
                       && tree->features.quantifiers >= 3
                       && !(RExC_seen & (NU_SEEN_VERB_OR_CODE | REG_GPOS_SEEN
                                        | REG_RECURSE_SEEN));
    const bool try_sums = NUREX_OPTIMIZE_REPEAT_SUMS
                       && tree->features.quantifiers >= 2;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    /* A loop over one character test needs something after it to be
     * disjoint from: a class, a choice, a literal or the end of the
     * string. A pattern with a single test and nothing else has no
     * such pair. */
    const U32 tests = tree->set_count + tree->features.shorthands
                    + tree->features.dots + tree->features.literals;
    /* A lookaround can run code or fire a verb before either the
     * guard or the suffix rejects a split. In \d+(?=1(?{...}))[ab]
     * each shorter run ending before a 1 can run the block. */
    const bool try_possessive = NUREX_OPTIMIZE_POSSESSIVE
                             && tree->features.quantifiers && tests
                             && !(tree->features.assertions
                                  && (RExC_seen & NU_SEEN_VERB_OR_CODE))
                             && (tests >= 2 || tree->features.alternatives
                                 || tree->features.end_tests);
    /* Factoring needs a surrounding choice and sequence, a nested
     * choice and at least three arms of sequence, class and word. */
    const bool try_prefix = NUREX_OPTIMIZE_FACTOR_PREFIXES && tree->used
                         && tree->features.alternatives && tree->count >= 12;
    if (!repeats && !tree->features.joined && !try_gaps && !try_sums && !try_prefix) {
        if (try_possessive && nurex_possessify(tree)) {
            NUREX_AST(tree, "Make disjoint repeats possessive");
            DEBUG_OPTIMISE_r(nurex_deparse(tree, NU_PREVIEW));
        }
        nurex_show_rewrite(tree);
        return;
    }
    assert(!tree->choices && !tree->analysis && !tree->current);
    ENTER;
    if (repeats)
        SAVEFREEPV(repeats);

#ifdef DEBUGGING
    /* Until the batch finishes, the old slots describe the input plan.
     * The printer deliberately reads those slots alongside the links. */
    tree->index_current = false;
#endif
    bool changed = false;
    const U32 splice_end = repeats || tree->features.joined ? old_count : 0;
    for (U32 i = 0; i < splice_end; ) {
        nurex_node *source = old[i];
        if (nurex_removed_by_joining(source)) {
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  parse #%u [%u,%u) %s removed (%u nodes)\n",
                (unsigned)source->origin, (unsigned)source->start,
                (unsigned)source->end, nurex_kind_name(source->kind),
                (unsigned)(source->after - i)));
            nurex_detach(source);
            changed = true;
            NUREX_AST_EDIT(tree, (aTHX_ tree, "remove #%u, used up by a join",
                                  (unsigned)source->origin));
            i = source->after;
            continue;
        }

        const U32 atom = repeats ? repeats[i].atom : 0;
        nurex_node *node = atom ? old[atom] : source;
        if (repeats && repeats[i].product == NU_OPTIONAL_GROUP) {
            node->repeat_max = 1;
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  parse #%u keeps {0,1} (unbounded inner, gap after zero)\n",
                (unsigned)source->origin));
        }
        else if (repeats && repeats[i].product == NU_SINGLE_PASS) {
            node->repeat_max = 1;
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  parse #%u keeps one pass over its run\n",
                (unsigned)source->origin));
        }
        else if (atom && repeats[i].product) {
            node->repeat_min = repeats[i].min;
            node->repeat_max = repeats[i].max;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
            if (node->origin < tree->debug_rewrite_count)
                tree->debug_rewrites[node->origin].flags |= NU_REWRITE_REPEAT;
            if (tree->source_parts && node != source) {
                SV *const parts = S_nurex_source_parts(aTHX_ tree, node);
                for (const nurex_node *wrapper = node->up; wrapper; wrapper = wrapper->up) {
                    if (wrapper->quantified)
                        S_nurex_add_source_part(aTHX_ parts, wrapper->quant_start, wrapper->end);
                    if (wrapper == source)
                        break;
                }
            }
#endif
            DEBUG_OPTIMISE_MORE_r({
                re_printf("  parse #%u [%u,%u) repeats parse #%u {%u",
                    (unsigned)source->origin, (unsigned)source->start,
                    (unsigned)source->end, (unsigned)node->origin,
                    (unsigned)node->repeat_min);
                if (node->repeat_max == REG_INFTY)
                    re_printf(",");
                else if (node->repeat_min != node->repeat_max)
                    re_printf(",%u", (unsigned)node->repeat_max);
                re_printf("}%s\n", repeats[i].product == NU_FIXED_COUNT ? ""
                          : repeats[i].product == NU_UNIT_MINIMUM ? " (inner minimum one)"
                          : repeats[i].product == NU_OPEN_INNER ? " (unbounded inner)"
                          : repeats[i].product == NU_EMPTY_INNER ? " (inner minimum zero)"
                          : " (fixed suffix to \\z)");
            });
        }
        else if (atom) {
            node->quantified = true;
            node->repeat_min = source->repeat_min;
            node->repeat_max = source->repeat_max;
            node->quantifier_mode = source->quantifier_mode;
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  parse #%u [%u,%u) moves quantifier to parse #%u\n",
                (unsigned)source->origin, (unsigned)source->start,
                (unsigned)source->end, (unsigned)node->origin));
        }
        if (!atom) {
            i++;
            continue;
        }
        changed = true;
        nurex_replace(source, node);
        NUREX_AST_EDIT(tree, (aTHX_ tree, "fold #%u into a repeat of #%u",
                              (unsigned)source->origin, (unsigned)node->origin));
        i = source->after;
    }
    NUREX_AST(tree, "Apply repeat plans and splice joined literals");
    /* Summing a newly exposed pair in a?(?:a{2})+a? would discard
     * duplicate retries. Keep those independent counts separate. */
    const bool summed = try_sums && nurex_sum_repeats(pRExC_state);
    if (summed)
        NUREX_AST(tree, "Sum adjacent repeats");
    const bool filled = try_gaps && nurex_fill_repeat_gaps(tree);
    if (filled)
        NUREX_AST(tree, "Fill repeat gaps");
    const bool factored = try_prefix && nurex_factor_prefixes(pRExC_state);
    if (factored)
        NUREX_AST(tree, "Factor common prefixes");
    changed = changed || filled || summed || factored;
    /* The old index still enumerates every surviving leaf. Read its
     * current sibling link so a sum or product can expose a new pair. */
    const bool possessive = try_possessive && nurex_possessify(tree);
    if (possessive)
        NUREX_AST(tree, "Make disjoint repeats possessive");
    PERL_UNUSED_VAR(possessive);
    DEBUG_OPTIMISE_r({
        if (repeats || filled || summed || possessive || factored)
            nurex_deparse(tree, NU_PREVIEW);
    });
    nurex_show_rewrite(tree);
    if (changed)
        nurex_index_tree(tree);
#ifdef DEBUGGING
    tree->index_current = true;
    nurex_check_index(tree, (U32)RExC_npar - 1);
#endif
    DEBUG_OPTIMISE_MORE_r(if (changed || repeats) {
        re_printf("nurex %s rewrite %u -> %u nodes\n",
                  factored ? "prefix"
                  : repeats || filled || summed ? "quantifier" : "literal",
                  (unsigned)old_count, (unsigned)tree->count);
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            re_printf("  parse #%u -> node #%u [%u,%u) %s\n",
                      (unsigned)node->origin, (unsigned)id,
                      (unsigned)node->start, (unsigned)node->end,
                      nurex_kind_name(node->kind));
        }
    });
    LEAVE;
}

/* (?:foo|bar)baz and (?:foobaz|barbaz) match the same text in the same
 * order of preference. The second gives the start-class trie longer
 * words, so a subject full of "foo" no longer enters the matcher at
 * each one only to fail on the next character. Move text from the
 * literal that follows a choice of plain words into each word, until
 * the shortest word fills about a machine word. Longer words than that
 * reject few further candidates and cost a copy per arm. The planner
 * still finds the common ending as a check string. */
#ifndef NUREX_OPTIMIZE_DISTRIBUTE
#  define NUREX_OPTIMIZE_DISTRIBUTE 1
#endif
#define NUREX_DISTRIBUTE_BYTES 8
#define NUREX_DISTRIBUTE_ARMS 16

/* Distribution copies text without its flags or quantifier. Accept
 * only a nonempty, unrepeated EXACT literal. */
static const nurex_node *
S_nurex_plain_word(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_PLAIN_WORD;

    return node->kind == NU_LITERAL && node->op == EXACT && !node->quantified
        && NUREX_LITERAL(node).match_length ? node : NULL;
}

/* Start at this sibling and skip nodes whose text has gone into
 * a neighbour. They can still be linked when distribution runs. */
static nurex_node *
S_nurex_live_sibling(nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_LIVE_SIBLING;

    while (node && nurex_removed_by_joining(node))
        node = node->next;
    return node;
}

/* Compile with -DNUREX_OPTIMIZE_DUPLICATES=0 to keep every arm of a choice,
 * whether or not an earlier one is the same. */
#ifndef NUREX_OPTIMIZE_DUPLICATES
#  define NUREX_OPTIMIZE_DUPLICATES 1
#endif

/* Look for equal arms in a table on the stack up to this many, and for more
 * in one that has at least two slots for each arm. */
#define NUREX_FEW_ARMS 8

#define NUREX_HASH_ADD(hash, value) STMT_START {                             \
        (hash) = ((hash) ^ (U32)(value)) * 0x9E3779B1U;                      \
        (hash) ^= (hash) >> 15;                                              \
    } STMT_END

/* Whether a node is a group that only holds its one arm together. */
static bool
S_nurex_plain_group(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_PLAIN_GROUP;

    return node->kind == NU_CHOICE && !node->quantified && !node->once
        && node->first_child && node->first_child == node->last_child;
}

/* Whether two lists of characters are the same, or both are missing. */
static bool
S_nurex_same_list(pTHX_ SV *a, SV *b)
{
    PERL_ARGS_ASSERT_NUREX_SAME_LIST;

    return a && b ? invlistEQ_(a, b, false) : a == b;
}

/* Compare two nodes, but not what is in them. This is about what they were
 * read as, so [a] and a differ although they match the same. A kind that is
 * not listed never compares equal. */
static bool
S_nurex_same_node(pTHX_ const struct nurex_tree *tree,
                  const nurex_node *a, const nurex_node *b)
{
    PERL_ARGS_ASSERT_NUREX_SAME_NODE;

    if (a->kind != b->kind || a->op != b->op
        || a->quantified != b->quantified || a->once != b->once
        || a->repeat_min != b->repeat_min || a->repeat_max != b->repeat_max
        || a->quantifier_mode != b->quantifier_mode
        || a->auto_possessive != b->auto_possessive
        || a->reserve_tail != b->reserve_tail
        || a->clear_captures != b->clear_captures
        || a->literal_form != b->literal_form
        || a->fold_charset != b->fold_charset
        || a->fold_classes != b->fold_classes
        || a->full_fold != b->full_fold
        || a->simple_backref != b->simple_backref
        || a->written_class != b->written_class
        || a->open_class != b->open_class)
        return false;

    switch (a->kind) {
        case NU_CHOICE:
        case NU_SEQUENCE:
        case NU_ATOMIC:
        case NU_CLASS:
        case NU_LINEBREAK:
        case NU_GRAPHEME:
            return true;
        case NU_LITERAL:
            return NUREX_LITERAL(a).length == NUREX_LITERAL(b).length
                && NUREX_LITERAL(a).match_length == NUREX_LITERAL(b).match_length
                && memEQ(tree->literals + NUREX_OFFSET(a),
                         tree->literals + NUREX_OFFSET(b),
                         NUREX_LITERAL(a).match_length);
        case NU_CODEPOINT:
            return NUREX_TEXT(a).codepoint == NUREX_TEXT(b).codepoint;
        case NU_WIDE_SEQUENCE:
            return NUREX_WIDE_SEQUENCE(a).flags == NUREX_WIDE_SEQUENCE(b).flags
                && sv_eq(NUREX_WIDE_SEQUENCE(a).text, NUREX_WIDE_SEQUENCE(b).text);
        case NU_POSIX:
            return NUREX_POSIX_ID(a) == NUREX_POSIX_ID(b);
        case NU_BOUNDARY:
            return NUREX_BOUNDARY(a) == NUREX_BOUNDARY(b);
        case NU_ANCHOR:
            return NUREX_ABSOLUTE_START(a) == NUREX_ABSOLUTE_START(b);
        case NU_ASSERTION:
            /* Two lookbehinds that were written differently can be the same by
             * now, but still begin at different places */
            return NUREX_ASSERTION(a) == NUREX_ASSERTION(b)
                && NUREX_LEAST(a) == NUREX_LEAST(b)
                && NUREX_BYTE_LEAST(a) == NUREX_BYTE_LEAST(b)
                && NUREX_BYTE_MOST(a) == NUREX_BYTE_MOST(b);
        case NU_SCRIPT_RUN:
            return NUREX_ATOMIC_RUN(a) == NUREX_ATOMIC_RUN(b);
        case NU_BACKREF:
        case NU_CALL:
        case NU_CONDITIONAL:
            return NUREX_REF(a).target == NUREX_REF(b).target
                && NUREX_REF(a).number == NUREX_REF(b).number
                && NUREX_REF(a).numbering == NUREX_REF(b).numbering
                && NUREX_REF(a).predicate == NUREX_REF(b).predicate
                && (NUREX_REF(a).name && NUREX_REF(b).name
                    ? sv_eq(NUREX_REF(a).name, NUREX_REF(b).name)
                    : NUREX_REF(a).name == NUREX_REF(b).name);
        case NU_SET: {
            const resolved_regclass *left = &tree->classes[NUREX_SET_ID(a)];
            const resolved_regclass *right = &tree->classes[NUREX_SET_ID(b)];
            /* S_nurex_hash_node() leaves out classes with sequences, and
             * those with a property that is looked up when matching. */
            return NUREX_TEXT(a).class_flags == NUREX_TEXT(b).class_flags
                && left->invert == right->invert
                && left->flags == right->flags
                && left->posixl == right->posixl
                && left->depends == right->depends
                && left->locale == right->locale
                && left->non_newline == right->non_newline
                && left->has_single_chars == right->has_single_chars
                && left->folded_literal == right->folded_literal
                && (!left->folded_literal || left->codepoint == right->codepoint)
                && nurex_same_list(left->codepoints, right->codepoints)
                && nurex_same_list(left->utf8_only, right->utf8_only)
                && nurex_same_list(left->locale_only, right->locale_only)
                && nurex_same_list(left->letters, right->letters)
                && nurex_same_list(left->folded_letters, right->folded_letters);
        }
        default:
            return false;
    }
}

/* Compare two subtrees. A sequence with nothing but a plain group in it is
 * the sequence in that group. The parser limits how deep groups nest. */
static bool
S_nurex_same_tree(pTHX_ const struct nurex_tree *tree,
                  const nurex_node *a, const nurex_node *b)
{
    PERL_ARGS_ASSERT_NUREX_SAME_TREE;

    if (a->kind == NU_SEQUENCE && b->kind == NU_SEQUENCE) {
        while (a->first_child && a->first_child == a->last_child
               && nurex_plain_group(a->first_child))
            a = a->first_child->first_child;
        while (b->first_child && b->first_child == b->last_child
               && nurex_plain_group(b->first_child))
            b = b->first_child->first_child;
    }
    if (!nurex_same_node(tree, a, b))
        return false;

    const nurex_node *left = a->first_child;
    const nurex_node *right = b->first_child;
    for (; left && right; left = left->next, right = right->next)
        if (!nurex_same_tree(tree, left, right))
            return false;
    return left == right;
}

/* A number that is the same for subtrees that S_nurex_same_tree() finds
 * equal, given the numbers of the children in 'hashes'. Zero is for one that
 * has to stay even if there is another like it. A capture shows which arm
 * matched, a verb changes what a failure does, and a code block can see
 * that it runs again. A call can lead to either of the last two, and then
 * 'keep_calls' is set. */
static U32
S_nurex_hash_node(pTHX_ const struct nurex_tree *tree, U32 id, const U32 *hashes,
                  bool keep_calls)
{
    PERL_ARGS_ASSERT_NUREX_HASH_NODE;

    const nurex_node *node = tree->nodes[id];
    U32 hash = 0;
    U32 text = 0;
    NUREX_HASH_ADD(hash, node->kind + 1);
    NUREX_HASH_ADD(hash, node->op);
    if (node->quantified) {
        NUREX_HASH_ADD(hash, node->repeat_min);
        NUREX_HASH_ADD(hash, node->repeat_max);
        NUREX_HASH_ADD(hash, node->quantifier_mode);
    }

    switch (node->kind) {
        case NU_CAPTURE:
        case NU_RESET:              /* Without a capture it is a NU_CHOICE */
        case NU_VERB:
        case NU_EVAL:
        case NU_FOLD_CLASS_RUN:
            return 0;
        case NU_LITERAL:
            PERL_HASH(text, tree->literals + NUREX_OFFSET(node),
                      NUREX_LITERAL(node).match_length);
            NUREX_HASH_ADD(hash, text);
            break;
        case NU_CODEPOINT:
            NUREX_HASH_ADD(hash, NUREX_TEXT(node).codepoint);
            break;
        case NU_POSIX:
            NUREX_HASH_ADD(hash, NUREX_POSIX_ID(node));
            break;
        case NU_BOUNDARY:
            NUREX_HASH_ADD(hash, NUREX_BOUNDARY(node));
            break;
        case NU_ASSERTION:
            NUREX_HASH_ADD(hash, NUREX_ASSERTION(node));
            NUREX_HASH_ADD(hash, NUREX_LEAST(node));
            NUREX_HASH_ADD(hash, NUREX_BYTE_LEAST(node));
            NUREX_HASH_ADD(hash, NUREX_BYTE_MOST(node));
            break;
        case NU_CALL:
            if (keep_calls)
                return 0;
            /* FALLTHROUGH */
        case NU_BACKREF:
        case NU_CONDITIONAL:
            NUREX_HASH_ADD(hash, NUREX_REF(node).target);
            break;
        case NU_SET: {
            const resolved_regclass *set = &tree->classes[NUREX_SET_ID(node)];
            if (set->multi_matches || set->excluded || set->complements
                || set->required || set->runtime_defns || set->locale_properties)
                return 0;
            NUREX_HASH_ADD(hash, set->invert);
            NUREX_HASH_ADD(hash, set->posixl);
            if (set->codepoints && invlist_len_(set->codepoints)) {
                PERL_HASH(text, (const char *)invlist_array(set->codepoints),
                          invlist_len_(set->codepoints) * sizeof(UV));
                NUREX_HASH_ADD(hash, text);
            }
            break;
        }
        default:
            break;
    }

    /* The index still has arms that were dropped. Those have no parent. */
    U32 children = 0;
    U32 only = 0;
    for (U32 child = id + 1; child < node->after; child = tree->nodes[child]->after) {
        if (tree->nodes[child]->up != node)
            continue;
        if (!hashes[child])
            return 0;
        NUREX_HASH_ADD(hash, hashes[child]);
        children++;
        only = child;
    }
    /* A plain group counts as what is in it if a sequence has nothing else,
     * so give both the number of the inner sequence. */
    if (children == 1
        && (nurex_plain_group(node)
            || (node->kind == NU_SEQUENCE && nurex_plain_group(tree->nodes[only]))))
        return hashes[only];
    return hash ? hash : 1;
}

/* (?:X|Y|X) is (?:X|Y). The second X is tried from the same position as the
 * first, with the same captures, after the first failed or what follows the
 * choice did. It ends the same way. A row of n such groups in front of
 * something that fails would try that 2**n times. Without the copies, a
 * choice may also become a class or a trie, or be left with one arm.
 *
 * Do not call this if tree->retries_counted is set, as a code block can count
 * the attempts then, even one that is written before the choice. A group can
 * be repeated or called. Verbs elsewhere in the pattern only see what the
 * first X has shown them already.
 *
 * What is decided about the pattern as it was written is settled by now, such
 * as the warnings and whether a (*COMMIT) moves behind a \G. Do not call this
 * either if matching itself can give a warning, as that depends on which arms
 * are tried. What is measured later, such as the greatest length of a
 * lookbehind, is the same with one X as with two. Its least length can have
 * been measured before, and arms in which that differs are not the same.
 *
 * Work from the inside out, so that ((?:a|a)|(?:a|a)) has two equal arms by
 * the time the outer group is reached. The arms of a group are found by
 * hash, so that a list of thousands of words is not compared pairwise. */
static bool
S_nurex_drop_duplicates(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_DROP_DUPLICATES;

    assert(!tree->retries_counted);
    /* An arm that calls a group does all that the group does, so a verb or a
     * code block there counts as one in the arm. Rather than find out which
     * groups lead to one, keep every arm with a call if the pattern has any. */
    bool keep_calls = false;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        keep_calls |= node->kind == NU_VERB || node->kind == NU_EVAL;
    }

    bool changed = false;
    U32 *hashes;
    Newx(hashes, tree->count, U32);
    SAVEFREEPV(hashes);

    for (U32 i = tree->count; i-- > 0; ) {
        nurex_node *group = tree->nodes[i];
        if (group->first_child != group->last_child
            && group->kind != NU_SEQUENCE && group->kind != NU_CONDITIONAL)
        {
            U32 few[2 * NUREX_FEW_ARMS] = { 0 };
            U32 *table = few;
            U32 slots = C_ARRAY_LENGTH(few);
            U32 arms = 0;
            for (const nurex_node *arm = group->first_child; arm; arm = arm->next)
                arms++;
            if (arms > NUREX_FEW_ARMS) {
                while (slots / 2 < arms)
                    slots *= 2;
                Newxz(table, slots, U32);
            }

            for (U32 id = i + 1; id < group->after; id = tree->nodes[id]->after) {
                nurex_node *arm = tree->nodes[id];
                assert(arm->up == group);
                if (!hashes[id])
                    continue;
                U32 slot = hashes[id] & (slots - 1);
                while (table[slot]
                       && (hashes[table[slot]] != hashes[id]
                           || !nurex_same_tree(tree, tree->nodes[table[slot]], arm)))
                    slot = (slot + 1) & (slots - 1);
                if (!table[slot]) {
                    table[slot] = id;
                    continue;
                }
                nurex_drop_arm(tree, arm, "an earlier one is the same");
                NUREX_AST_EDIT(tree, (aTHX_ tree, "drop #%u, the same as #%u",
                                      (unsigned)arm->origin,
                                      (unsigned)tree->nodes[table[slot]]->origin));
                changed = true;
            }
            if (table != few)
                Safefree(table);
        }
        hashes[i] = nurex_hash_node(tree, i, hashes, keep_calls);
    }
    if (changed)
        nurex_renumber(tree);
    return changed;
}

/* A class is a set, so characters in it with the same fold are one member. Drop
 * the arms of the others, also where S_nurex_drop_duplicates() has to keep
 * those of a choice. A class can be left with one arm. No letter beside it was
 * joined to it while it had more, and lost_copies keeps that so. */
static void
S_nurex_drop_class_copies(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_DROP_CLASS_COPIES;

    bool changed = false;
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *arm = tree->nodes[i];
        nurex_node *group = arm->up;
        if (!arm->class_copy || !group || group->first_child == group->last_child)
            continue;
        nurex_drop_arm(tree, arm, "a member of the class with the same fold");
        NUREX_AST_EDIT(tree, (aTHX_ tree, "drop #%u, a fold that #%u has",
                              (unsigned)arm->origin, (unsigned)group->origin));
        group->lost_copies = true;
        changed = true;
    }
    if (changed)
        nurex_renumber(tree);
}

/* Compile with -DNUREX_OPTIMIZE_CLASS_CHOICES=0 to keep an alternation
 * of single characters as a choice. */
#ifndef NUREX_OPTIMIZE_CLASS_CHOICES
#  define NUREX_OPTIMIZE_CLASS_CHOICES 1
#endif

/* Add the characters of one arm to those of the arms before it, and
 * notice any that an earlier arm has as well. *narrow stays NULL until
 * /d gives an arm a second set, for a subject that is not UTF-8. From
 * then on it holds what all the arms match in such a subject. */
static void
S_nurex_add_members(pTHX_ SV **chars, SV **narrow, const nurex_edge *arm,
                    bool *overlap)
{
    PERL_ARGS_ASSERT_NUREX_ADD_MEMBERS;

    if (arm->narrow && *chars && !*narrow)
        *narrow = invlist_clone(*chars, NULL);
    const unsigned rules = arm->narrow || *narrow ? 2 : 1;
    for (unsigned rule = 0; rule < rules; rule++) {
        SV ** const into = rule ? narrow : chars;
        SV * const set = NUREX_EDGE_LIST(arm, rule);
        const bool invert = NUREX_EDGE_INVERT(arm, rule);
        if (*into && invlist_len_(*into) && !*overlap)
            *overlap = !nurex_disjoint_sets(*into, false, set, invert,
                                            rule ? U8_MAX : UV_MAX);
        invlist_union_maybe_complement_2nd_(*into, set, invert, into);
    }
}

/* Describe a class that matches 'chars' in a UTF-8 subject and 'narrow'
 * in any other. S_nurex_class_edge() reads the same fields back. A class
 * under /d has only two ways for them to differ. Some Latin-1 members
 * can count for UTF-8 alone, as in \w, or a byte above ASCII can match
 * whatever it is, as in \W. Return false for sets that need more than
 * that, such as those of [^\w\xe9]|a, where every byte above ASCII but
 * one matches. */
static bool
S_nurex_split_members(pTHX_ resolved_regclass *set, SV *chars, SV *narrow)
{
    PERL_ARGS_ASSERT_NUREX_SPLIT_MEMBERS;

    set->codepoints = chars;
    if (!narrow)
        return true;

    SV *only_wide = NULL, *only_narrow = NULL;
    invlist_intersection_(chars, PL_Latin1, &only_wide);
    invlist_subtract_(only_wide, narrow, &only_wide);
    SAVEFREESV(only_wide);
    invlist_intersection_(narrow, PL_Latin1, &only_narrow);
    invlist_subtract_(only_narrow, chars, &only_narrow);
    SAVEFREESV(only_narrow);

    if (invlist_len_(only_narrow)) {
        SV *missing = NULL;
        invlist_subtract_(PL_UpperLatin1, narrow, &missing);
        const bool all = !invlist_len_(missing);
        SvREFCNT_dec_NN(missing);
        /* No rule tells the two kinds of subject apart in ASCII. */
        assert(!all || !invlist_len_(only_wide));
        if (!all)
            return false;
        set->flags = ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared;
        set->depends = true;
    }
    else if (invlist_len_(only_wide)) {
        invlist_subtract_(chars, only_wide, &chars);
        /* The node has nowhere to note members that need UTF-8 once its
         * argument says that everything outside the bitmap matches. */
        if (!invlist_len_(chars)
            || (invlist_highest(chars) == UV_MAX
                && invlist_highest_range_start(chars) <= NUM_ANYOF_CODE_POINTS))
            return false;
        set->codepoints = chars;
        set->utf8_only = only_wide;
        set->depends = true;
    }
    return true;
}

/* The single characters that one arm of a choice can match, when the
 * arm is nothing else: one unrepeated character of plain text, a
 * folded ASCII character, a dot, or a class or shorthand whose members
 * the pattern settles for each encoding of the subject. */
static bool
S_nurex_arm_characters(pTHX_ const struct nurex_tree *tree,
                       const nurex_node *arm, SV **chars, SV **narrow,
                       bool *overlap)
{
    PERL_ARGS_ASSERT_NUREX_ARM_CHARACTERS;

    const nurex_node *atom = arm->first_child;
    if (arm->kind != NU_SEQUENCE || !atom || atom != arm->last_child
        || atom->quantified)
        return false;

    /* A plain group around a single atom is that atom. */
    while (atom->kind == NU_CHOICE) {
        const nurex_node *inner = atom->first_child;
        if (!inner || inner != atom->last_child || inner->kind != NU_SEQUENCE
            || !inner->first_child || inner->first_child != inner->last_child
            || inner->first_child->quantified)
            return false;
        atom = inner->first_child;
    }
    if (NUREX_OUTPUT_LETTER(tree, atom))
        return false;
    if (atom->kind == NU_LITERAL) {
        const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(atom);
        const U16 length = NUREX_LITERAL(atom).length;
        if (!length || length != NUREX_LITERAL(atom).match_length
            || length != (tree->utf8 ? UTF8SKIP(text) : 1))
            return false;
        const UV cp = tree->utf8 ? valid_utf8_to_uvchr(text, NULL) : *text;
        /* EXACT_NF is text under /i that has no case to fold. */
        const bool folds = atom->op != EXACT && atom->op != EXACT_NF;
        /* A folded ASCII character matches itself, and a letter its
         * two cases, whatever the encoding of the subject. Outside
         * /aa two letters each have one more partner, which only a
         * UTF-8 subject can hold, so the set is the same under /d as
         * under /u. The other folded characters are left as a
         * choice: some match two characters and some depend on the
         * locale or the encoding. */
        if (folds && ((atom->op != EXACTFU && atom->op != EXACTFAA
                       && atom->op != EXACTF) || !isASCII(cp)))
            return false;
        UV members[3] = { cp };
        unsigned count = 1;
        if (folds && isALPHA_A(cp)) {
            members[0] = toUPPER_A(cp);
            members[count++] = toLOWER_A(cp);
            if (atom->op != EXACTFAA) {
                if (members[1] == 'k')
                    members[count++] = KELVIN_SIGN;
                else if (members[1] == 's')
                    members[count++] = LATIN_SMALL_LETTER_LONG_S;
            }
        }
        for (unsigned i = 0; i < count; i++) {
            if ((*chars && invlist_contains_cp_(*chars, members[i]))
                || (*narrow && members[i] <= U8_MAX
                    && invlist_contains_cp_(*narrow, members[i])))
                *overlap = true;
            *chars = add_cp_to_invlist(*chars, members[i]);
            if (*narrow)
                *narrow = add_cp_to_invlist(*narrow, members[i]);
        }
        return true;
    }
    nurex_edge edge = { .kind = NU_EDGE_SET };
    if (atom->kind == NU_CLASS) {
        if (atom->op != REG_ANY && atom->op != SANY)
            return false;
        edge.invert = atom->op == REG_ANY;
        edge.codepoints = edge.invert ? add_cp_to_invlist(NULL, '\n')
                                      : add_range_to_invlist_(NULL, 0, UV_MAX);
        nurex_add_members(chars, narrow, &edge, overlap);
        SvREFCNT_dec_NN(edge.codepoints);
        return true;
    }
    /* Under /ii, or in a (*fold_classes:...), a class can stand for the
     * letters in it, which join the letters of its neighbours. */
    if (atom->kind == NU_SET
        && (atom->fold_classes || atom->open_class
            || (NUREX_TEXT(atom).class_flags & RXf_PMf_FOLD_FULL)))
        return false;
    if (!nurex_class_edge(tree, atom, &edge))
        return false;
    nurex_add_members(chars, narrow, &edge, overlap);
    return true;
}

/* (?:a|b|[cd]) matches one character from a set, whichever arm takes
 * it, and leaves the same state behind. As a class it is a single test,
 * and a repeat of it needs no loop over a choice. The first arm's atom
 * becomes the class and the other arms go.
 *
 * Arms that share a character, as in (?:a|[ab]), match it once each
 * before the choice fails. The class matches it once, so those are
 * only merged where a repeated attempt cannot be observed. */
static void
S_nurex_class_choices(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_CLASS_CHOICES;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    bool changed = false;
    int merge_retries = -1;     /* Not asked yet */
    /* Innermost first, so ((?:a|b)|c) sees the class its first arm
     * became. The arms that go follow their choice in the index and
     * have been visited by then. */
    for (U32 i = tree->count; i-- > 0; ) {
        nurex_node *choice = tree->nodes[i];
        /* The arms of a lookaround or an atomic group belong to it. */
        if ((choice->kind != NU_CHOICE && choice->kind != NU_CAPTURE
             && choice->kind != NU_ASSERTION && choice->kind != NU_ATOMIC)
            || !choice->first_child || choice->first_child == choice->last_child)
            continue;

        SV *chars = NULL, *narrow = NULL;
        bool overlap = false;
        const nurex_node *arm;
        for (arm = choice->first_child; arm; arm = arm->next) {
            if (!nurex_arm_characters(tree, arm, &chars, &narrow, &overlap))
                break;
        }
        if (chars)
            SAVEFREESV(chars);
        if (narrow)
            SAVEFREESV(narrow);
        if (arm || !chars || !invlist_len_(chars))
            continue;
#ifdef DEBUGGING
        /* Under use bytes a property such as \p{Lu} is legal, but the
         * explicit class we would print for it can contain forbidden
         * wide escapes. This applies even with an explicit /u. */
        if (tree->output && IN_BYTES && invlist_highest(chars) > U8_MAX)
            continue;
#endif

        /* Arms that all match one character are not worth a class, and
         * their text has to stay where the literal pool has it. */
        const UV * const ranges = invlist_array(chars);
        if (invlist_len_(chars) == 2 && ranges[1] == ranges[0] + 1)
            continue;
        if (overlap) {
            if (merge_retries < 0)
                merge_retries = nurex_can_merge_retries(tree);
            if (!merge_retries)
                continue;
        }

        if (tree->set_count == tree->set_capacity) {
            const Size_t limit = MIN(U32_MAX, Size_t_MAX / sizeof(*tree->classes));
            if (tree->set_capacity > limit / 2)
                continue;
            const U32 capacity = tree->set_capacity ? 2 * tree->set_capacity : 4;
            Renew(tree->classes, capacity, resolved_regclass);
            tree->set_capacity = capacity;
        }
        resolved_regclass *set = &tree->classes[tree->set_count];
        Zero(set, 1, resolved_regclass);
        if (!nurex_split_members(set, chars, narrow))
            continue;
        set->has_single_chars = true;

        nurex_node *atom = choice->first_child->first_child;
#ifdef DEBUGGING
        const U32 arms_start = atom->start;
#endif
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
        if (atom->origin < tree->debug_rewrite_count)
            tree->debug_rewrites[atom->origin].flags |= NU_REWRITE_CLASS;
        if (tree->source_parts) {
            SV *const parts = S_nurex_source_parts(aTHX_ tree, atom);
            for (const nurex_node *choice_arm = choice->first_child->next;
                 choice_arm; choice_arm = choice_arm->next)
                S_nurex_add_source_part(aTHX_ parts, choice_arm->start, choice_arm->end);
        }
#endif
        if (atom->first_child)
            nurex_detach(atom->first_child);
        atom->end = choice->first_child->end = choice->last_child->end;
        atom->kind = NU_SET;
        atom->op = END;
        atom->literal_form = NU_LITERAL_CLASS;
        NUREX_TEXT(atom).class_flags = 0;
        NUREX_SET_ID(atom) = tree->set_count++;
#ifdef DEBUGGING
        /* \w has some 1,500 boundaries. Keep where its arm is written
         * rather than print them all. A repeat that joins another can
         * change the bounds of the node. A class that depends on the
         * subject has no other spelling. */
        if (set->depends || invlist_len_(chars) > NUREX_PRINTED_BOUNDARIES) {
            atom->print_arms = true;
            NUREX_ARMS_START(atom) = arms_start;
            NUREX_ARMS_END(atom) = atom->end;
        }
#endif
        while (choice->last_child != choice->first_child)
            nurex_detach(choice->last_child);
        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u [%u,%u) becomes a class of its single characters\n",
            (unsigned)choice->origin, (unsigned)choice->start,
            (unsigned)choice->end));
        changed = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u becomes a class of its single characters",
                              (unsigned)choice->origin));
    }
    if (!changed)
        return;
#ifdef DEBUGGING
    tree->index_current = false;
#endif
    nurex_index_tree(tree);
#ifdef DEBUGGING
    tree->index_current = true;
#endif
}

/* Compile with -DNUREX_OPTIMIZE_ASSERTIONS=0 to keep every lookahead
 * the pattern has. */
#ifndef NUREX_OPTIMIZE_ASSERTIONS
#  define NUREX_OPTIMIZE_ASSERTIONS 1
#endif

/* How many items after a lookahead are examined for the character
 * they start with. */
#define NUREX_FOLLOWING_LIMIT 16

/* The first character of whatever follows 'node' in its sequence. The
 * result is nullable when the sequence can end before consuming one. */
static nurex_edge
S_nurex_following_edge(pTHX_ const struct nurex_tree *tree,
                       const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLLOWING_EDGE;

    nurex_edge edge = { .kind = NU_EDGE_EMPTY, .nullable = true };
    unsigned limit = NUREX_FOLLOWING_LIMIT;
    for (const nurex_node *part = node->next; part; part = part->next) {
        /* Every lookahead in a run of optional items or position tests
         * would otherwise walk the rest of the run. */
        if (!limit--) {
            edge.kind = NU_EDGE_UNKNOWN;
            break;
        }
        const nurex_edge child = nurex_edge_of(tree, part, NU_EDGE_THROUGH, 0);
        nurex_merge_edges(&edge, &child);
        edge.nullable = child.nullable;
        /* Neither kind can become known again, so a long run of
         * lookaheads does not walk the rest of it once each. */
        if (!child.nullable || edge.kind == NU_EDGE_UNKNOWN
            || edge.kind == NU_EDGE_EFFECT)
            break;
    }
    return edge;
}

/* Every character of 'inner' is one of 'outer'. Where /d gives either a
 * second set for a subject that is not UTF-8, that holds under both
 * rules. Such a subject has nothing above 255, so only the characters
 * up to there count for it. Without that limit \d would not lie within
 * \w, whose set for such a subject is ASCII, while \d has one set for
 * both and lists the digits of every script. Both edges are known. */
static bool
S_nurex_edge_within(pTHX_ const nurex_edge *inner, const nurex_edge *outer)
{
    PERL_ARGS_ASSERT_NUREX_EDGE_WITHIN;

    if (outer->kind == NU_EDGE_POINT)
        return inner->kind == NU_EDGE_POINT && inner->point == outer->point;

    const unsigned rules = inner->narrow || outer->narrow ? 2 : 1;
    for (unsigned narrow = 0; narrow < rules; narrow++) {
        SV * const theirs = NUREX_EDGE_LIST(outer, narrow);
        const bool theirs_invert = NUREX_EDGE_INVERT(outer, narrow);
        if (inner->kind == NU_EDGE_POINT) {
            if (cBOOL(invlist_contains_cp_(theirs, inner->point))
                == theirs_invert)
                return false;
            continue;
        }
        /* Inside a set is the same as outside its complement. */
        SV * const ours = NUREX_EDGE_LIST(inner, narrow);
        if (!invlist_len_(ours) || !invlist_len_(theirs)
            || !nurex_disjoint_sets(ours, NUREX_EDGE_INVERT(inner, narrow),
                                    theirs, !theirs_invert,
                                    narrow ? U8_MAX : UV_MAX))
            return false;
    }
    return true;
}

/* The one unrepeated character test that is all a lookahead contains,
 * as in (?=[a-z]) or (?=x), with the characters it accepts. */
static bool
S_nurex_single_test(pTHX_ const struct nurex_tree *tree,
                    const nurex_node *assertion, nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_SINGLE_TEST;

    const nurex_node *arm = assertion->first_child;
    if (!arm || arm != assertion->last_child || arm->kind != NU_SEQUENCE)
        return false;
    const nurex_node *atom = arm->first_child;
    if (!atom || atom != arm->last_child || atom->quantified
        || atom->repeat_min != 1 || atom->repeat_max != 1)
        return false;

    if (atom->kind == NU_LITERAL) {
        const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(atom);
        if (NUREX_LITERAL(atom).match_length
            != (tree->utf8 ? UTF8SKIP(text) : 1))
            return false;
    }
    else if (atom->kind != NU_SET && atom->kind != NU_POSIX)
        return false;
    *edge = nurex_edge_of(tree, atom, 0, 0);
    return NUREX_EDGE_IS_KNOWN(edge);
}

/* The characters the body of a lookahead can start with, when the
 * body is made only of text, classes and groups of them. Anything else
 * could do something that removing the lookahead would lose. */
static bool
S_nurex_plain_body(pTHX_ const struct nurex_tree *tree,
                   const nurex_node *assertion, U32 id, nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_PLAIN_BODY;

    for (U32 i = id + 1; i < assertion->after; i++) {
        const U16 kind = tree->nodes[i]->kind;
        if (kind != NU_LITERAL && kind != NU_SET && kind != NU_POSIX
            && kind != NU_SEQUENCE && kind != NU_CHOICE)
            return false;
    }
    const nurex_edge none = { .kind = NU_EDGE_EMPTY };
    *edge = none;
    for (const nurex_node *arm = assertion->first_child; arm; arm = arm->next) {
        const nurex_edge child = nurex_edge_of(tree, arm, 0, 0);
        nurex_merge_edges(edge, &child);
        edge->nullable |= child.nullable;
    }
    return NUREX_EDGE_IS_KNOWN(edge);
}

/* No character can start both paths. Both edges are known. */
static bool
S_nurex_edges_apart(pTHX_ const nurex_edge *a, const nurex_edge *b)
{
    PERL_ARGS_ASSERT_NUREX_EDGES_APART;

    if (a->kind == NU_EDGE_POINT)
        return b->kind == NU_EDGE_POINT ? a->point != b->point
                                        : nurex_disjoint_edge(b, a);
    return nurex_disjoint_edge(a, b);
}

/* Nothing outside an arm can tell that it is gone if it could never
 * match and is made only of text, classes, plain groups and lookaheads
 * over the same. A lookbehind stays, since it may be too long, and so does
 * a property that is not defined, since its test can die. Return the index of
 * the first node in the arm that is something else, or 0 if there is none. */
static U32
S_nurex_arm_obstacle(const struct nurex_tree *tree, const nurex_node *arm, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_ARM_OBSTACLE;

    for (U32 i = id + 1; i < arm->after; i++) {
        const U16 kind = tree->nodes[i]->kind;
        if (kind != NU_LITERAL && kind != NU_SET && kind != NU_POSIX
            && kind != NU_SEQUENCE && kind != NU_CHOICE
            && (kind != NU_ASSERTION || nurex_is_lookbehind(tree->nodes[i])))
            return i;
        if (nurex_is_late_set(tree, tree->nodes[i]))
            return i;
    }
    return 0;
}

/* A lookahead that tests one character says nothing when the text
 * after it must start with a character that passes anyway, as in
 * (?=[a-z])[a-f] or (?=\w)\d+. A negative lookahead says nothing when
 * what follows cannot start the way its body does, as in (?!\d)[a-z]+
 * or (?!foo)bar. Either one would cost the matcher a nested attempt at
 * every position it is reached, so drop it.
 *
 * Only what follows in the same sequence is considered, and it must
 * consume a character on every path, so that both tests are of the
 * same character. With a verb or a code block in the pattern the
 * number of attempts can be observed, and nothing is dropped. Nor is a
 * lookahead with a property that is not defined, which can die.
 *
 * The same comparison can show that the two tests contradict each
 * other, as in (?=\d)[a-z]+ or (?![abc])[ab]. Nothing that contains
 * such a pair can match, so an arm of a choice that does is removed. */
static void
S_nurex_drop_assertions(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_DROP_ASSERTIONS;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    bool changed = false;
    /* The last node found that keeps the arms around it. It rules out
     * every arm it lies in, so none of those is searched again. */
    U32 obstacle = 0;
    /* Last first, so (?=\w)(?=[a-z])a sees the 'a' from both. */
    for (U32 i = tree->count; i-- > 0; ) {
        nurex_node *node = tree->nodes[i];
        /* Keep one with a {1}, which has yet to be warned about. */
        if (node->kind != NU_ASSERTION || node->quantified || node->once
            || node->has_effect || !node->up || node->up->kind != NU_SEQUENCE)
            continue;
        const U8 type = NUREX_ASSERTION(node);
        if (type != NU_POSITIVE_LOOKAHEAD && type != NU_NEGATIVE_LOOKAHEAD)
            continue;

        const nurex_edge after = nurex_following_edge(tree, node);
        if (!NUREX_EDGE_IS_KNOWN(&after))
            continue;

        /* The lookahead either says nothing, or contradicts what
         * follows it, or neither can be shown. */
        nurex_edge body;
        bool implied, impossible;
        if (type == NU_POSITIVE_LOOKAHEAD) {
            if (!nurex_single_test(tree, node, &body))
                continue;
            implied = nurex_edge_within(&after, &body);
            impossible = !implied && nurex_edges_apart(&body, &after);
        }
        else {
            if (!nurex_plain_body(tree, node, i, &body))
                continue;
            implied = nurex_edges_apart(&body, &after);
            nurex_edge test;
            impossible = !implied && nurex_single_test(tree, node, &test)
                      && nurex_edge_within(&after, &test);
        }

        /* A contradiction makes its whole arm fail. Take the arm out
         * when other arms remain and it holds nothing but tests. */
        nurex_node *gone = node;
        if (!implied) {
            nurex_node * const arm = node->up;
            const nurex_node * const group = arm->up;
            assert(tree->nodes[node->parent] == arm);
            /* A flag change such as (?i) has no node, and one written
             * in an arm also governs the arms after it. Those arms have
             * their flags already, but the pattern printed from the
             * source would lose them along with this arm. */
            if (!impossible || !group
                || (node->parent < obstacle && obstacle < arm->after)
                || tree->features.flag_changes
                || (group->kind != NU_CHOICE && group->kind != NU_CAPTURE)
                || group->first_child == group->last_child)
                continue;
            const U32 found = nurex_arm_obstacle(tree, arm, node->parent);
            if (found) {
                obstacle = found;
                continue;
            }
            gone = arm;
        }

        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u [%u,%u) %s\n",
            (unsigned)gone->origin, (unsigned)gone->start, (unsigned)gone->end,
            gone == node ? "lookahead removed (implied by what follows)"
                         : "arm removed (its lookahead cannot succeed)"));
#ifdef DEBUGGING
        /* The printer copies the source between the nodes it knows of,
         * and would bring the text back. An arm takes one of the bars
         * beside it along. */
        if (tree->spelling) {
            const U32 from = gone != node && gone->prev ? gone->prev->end
                                                        : gone->start;
            const U32 to = gone != node && !gone->prev ? gone->next->start
                                                       : gone->end;
            memset(tree->spelling + from, NU_REMOVED, to - from);
        }
#endif
        nurex_detach(gone);
        changed = true;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "remove %s #%u",
                              gone == node ? "implied lookahead" : "unreachable arm",
                              (unsigned)gone->origin));
    }
    if (!changed)
        return;
#ifdef DEBUGGING
    tree->index_current = false;
#endif
    nurex_index_tree(tree);
#ifdef DEBUGGING
    tree->index_current = true;
#endif
}

/* Compile with -DNUREX_OPTIMIZE_DEAD=0 to keep the parts of a pattern that
 * can never match. */
#ifndef NUREX_OPTIMIZE_DEAD
#  define NUREX_OPTIMIZE_DEAD 1
#endif

/* How many nodes are looked at for one possessive loop or atomic group. */
#define NUREX_DEAD_STEPS 64

/* A letter or a character test, one step of a way through a pattern. */
struct nurex_unit {
    const nurex_node *node;
    U32 at;              /* Bytes before the letter in a literal */
};

/* A loop that keeps all that it took. It is over one unit, or over
 * alternatives that are one each. */
struct nurex_stop {
    const nurex_node *body;
    nurex_edge taken;    /* Characters it takes, not counting letters under /i */
    bool known;          /* There are some in 'taken' */
    unsigned steps;
};

/* What a part does behind such a loop, where none of its units match. */
#define NU_STOP_FAILS   1   /* It has no way through */
#define NU_STOP_STAYS   2   /* Each way through takes nothing */

/* What an arm has that matters if it is taken out. */
#define NU_ARM_HOLDS    1   /* Something that has to stay in the pattern */
#define NU_ARM_FIXED    2   /* Something that sees more than a match */

/* Read one letter of a literal under /i. Two literals under the same rules
 * match the same letter in the same places. That is not so for a character
 * that folds to several, which can still be in the text of one under /d, nor
 * under /l. *step is set to the length for any literal. */
static bool
S_nurex_unit_letter(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                    U32 at, UV *letter, STRLEN *step)
{
    PERL_ARGS_ASSERT_NUREX_UNIT_LETTER;

    assert(node->kind == NU_LITERAL && at < NUREX_LITERAL(node).match_length);
    const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node) + at;
    *step = 1;
    UV cp = tree->utf8 ? valid_utf8_to_uv(p, step) : *p;
    if (node->op != EXACTF && node->op != EXACTFU && node->op != EXACTFUP
        && node->op != EXACTFAA && node->op != EXACTFAA_NO_TRIE)
        return false;
    if (cp <= U8_MAX && (node->op != EXACTF || isASCII(cp)))
        cp = toLOWER_LATIN1(cp);
    if (invlist_contains_cp_(PL_HasMultiCharFold, cp))
        return false;
    *letter = cp;
    return true;
}

/* The characters that can match an ASCII letter under /i, or start with it.
 * A class takes whole characters, and a sharp s begins with an s even where
 * the pattern has nothing else behind that s yet: s+ and s(?:s) are only
 * joined later. A byte subject under /d has no such character. */
static bool
S_nurex_letter_edge(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                    nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_LETTER_EDGE;

    const U8 first = *((const U8 *)tree->literals + NUREX_OFFSET(node));
    if (!isASCII(first) || node->op == EXACTFS || !isEXACTFish(node->op)
        || node->op == EXACTFL || node->op == EXACTFLU8)
        return false;
    const UV letter = toLOWER_A(first);
    SV *set = sv_2mortal(nurex_fold_add_letter(NULL, letter));
    const U32 id = nurex_fold_letter(letter);
    if (id != NUREX_FOLD_NO_LETTER) {
        if (node->op == EXACTF)
            edge->narrow = sv_2mortal(invlist_clone(set, NULL));
        for (U32 i = 0; i < C_ARRAY_LENGTH(Multi_char_folds); i++)
            if (Multi_char_folds[i][1] == id)
                set = add_cp_to_invlist(set, Multi_char_folds[i][0]);
    }
    edge->codepoints = set;
    edge->kind = NU_EDGE_SET;
    return true;
}

/* The characters that a unit can match, or for a letter under /i the
 * characters that a match of it can start with. With 'exact' the unit
 * has to match all of them on their own, which rules such a letter out. */
static bool
S_nurex_unit_edge(pTHX_ const struct nurex_tree *tree, const nurex_unit *unit,
                  bool exact, nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_UNIT_EDGE;

    const nurex_node *node = unit->node;
    Zero(edge, 1, nurex_edge);
    if (node->kind != NU_LITERAL)
        return (exact || node->kind != NU_SET || !nurex_fold_class_joins(node))
            && nurex_loop_edge(tree, node, edge);
    if (node->op == EXACT || node->op == EXACT_NF) {
        const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node) + unit->at;
        edge->kind = NU_EDGE_POINT;
        edge->point = tree->utf8 ? valid_utf8_to_uv(p, NULL) : *p;
        return true;
    }
    return !exact && !unit->at && nurex_letter_edge(tree, node, edge);
}

/* Two literals that fold by the same rules. */
static bool
S_nurex_same_folds(const nurex_node *a, const nurex_node *b)
{
    PERL_ARGS_ASSERT_NUREX_SAME_FOLDS;

#define NUREX_FOLDS_AA(op) ((op) == EXACTFAA || (op) == EXACTFAA_NO_TRIE)
    return (a->op == EXACTF) == (b->op == EXACTF)
        && NUREX_FOLDS_AA(a->op) == NUREX_FOLDS_AA(b->op);
}

/* Whether 'test' matches wherever 'unit' does. */
static bool
S_nurex_unit_covers(pTHX_ const struct nurex_tree *tree, const nurex_unit *test,
                    const nurex_unit *unit)
{
    PERL_ARGS_ASSERT_NUREX_UNIT_COVERS;

    UV a, b;
    STRLEN step;
    if (test->node->kind == NU_LITERAL && unit->node->kind == NU_LITERAL
        && nurex_unit_letter(tree, test->node, test->at, &a, &step)
        && nurex_unit_letter(tree, unit->node, unit->at, &b, &step))
        return a == b && nurex_same_folds(test->node, unit->node);

    nurex_edge outer, inner;
    return nurex_unit_edge(tree, test, true, &outer)
        && nurex_unit_edge(tree, unit, false, &inner)
        && nurex_edge_within(&inner, &outer);
}

/* A node that is one or more units, leaving its quantifier aside. A class
 * with members that match several characters is not. */
static bool
S_nurex_is_units(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IS_UNITS;

    if (node->kind == NU_LITERAL)
        return NUREX_LITERAL(node).match_length && !node->written_class;
    /* A scoped class need not start or end at a character boundary. */
    return !node->fold_classes
        && (node->kind == NU_SET || node->kind == NU_POSIX || node->kind == NU_CLASS);
}

/* Whether a loop is over this. */
static bool
S_nurex_is_unit(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IS_UNIT;

    if (!nurex_is_units(node))
        return false;
    if (node->kind != NU_LITERAL)
        return true;
    const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
    return NUREX_LITERAL(node).match_length == (tree->utf8 ? UTF8SKIP(p) : 1);
}

/* Whether a node is a loop that has taken all it can when it is left, and
 * gives nothing back: s++, (?:s|t)*+, or an atomic group that ends in a
 * greedy loop, as (?>xs+) does. One with a maximum can leave some. */
static bool
S_nurex_loop_stop(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                  nurex_stop *stop)
{
    PERL_ARGS_ASSERT_NUREX_LOOP_STOP;

    if (node->kind == NU_ATOMIC && !node->quantified && node->first_child
        && node->first_child == node->last_child)
    {
        node = node->first_child->last_child;
        if (!node || node->quantifier_mode == NU_LAZY)
            return false;
    }
    else if (node->quantifier_mode != NU_POSSESSIVE)
        return false;
    if (!node->quantified || node->repeat_max != REG_INFTY)
        return false;

    Zero(stop, 1, nurex_stop);
    stop->body = node;
    stop->steps = NUREX_DEAD_STEPS;
    if (nurex_is_unit(tree, node)) {
        const nurex_unit unit = { node, 0 };
        stop->known = nurex_unit_edge(tree, &unit, true, &stop->taken);
        return true;
    }
    if (node->kind != NU_CHOICE || node->written_class)
        return false;
    for (const nurex_node *arm = node->first_child; arm; arm = arm->next) {
        const nurex_unit unit = { arm->first_child, 0 };
        if (!unit.node || unit.node != arm->last_child || unit.node->quantified
            || !nurex_is_unit(tree, unit.node) || !stop->steps--)
            return false;
        nurex_edge edge;
        if (nurex_unit_edge(tree, &unit, true, &edge))
            nurex_merge_edges(&stop->taken, &edge);
    }
    stop->known = stop->taken.kind == NU_EDGE_POINT
               || stop->taken.kind == NU_EDGE_SET
               || stop->taken.kind == NU_EDGE_UNION;
    return cBOOL(node->first_child);
}

/* Whether a unit can match from the second letter of a character on. Without
 * /i, and with a class, it is about whole characters. */
static bool
S_nurex_unit_inside(pTHX_ const struct nurex_tree *tree, const nurex_unit *unit)
{
    PERL_ARGS_ASSERT_NUREX_UNIT_INSIDE;

    const nurex_node *node = unit->node;
    UV letter;
    STRLEN step;
    if (node->kind != NU_LITERAL || node->op == EXACT || node->op == EXACT_NF)
        return false;
    if (!nurex_unit_letter(tree, node, unit->at, &letter, &step))
        return true;
    const U32 id = nurex_fold_letter(letter);
    if (id != NUREX_FOLD_NO_LETTER)
        for (U32 i = 0; i < MULTI_CHAR_FOLD_LETTERS; i++)
            if (NUREX_FOLD_HAS(Multi_char_fold_next[i], id))
                return true;
    return false;
}

/* Whether the loop would have gone on where this unit matches. A class with
 * no minimum can take nothing between two letters of one character, and the
 * second letter is not a character that it could have taken: s\w*+s is ss
 * there. That leaves only the letters of the loop. */
static bool
S_nurex_stop_takes(pTHX_ const struct nurex_tree *tree, const nurex_stop *stop,
                   const nurex_unit *unit)
{
    PERL_ARGS_ASSERT_NUREX_STOP_TAKES;

    const bool whole = stop->body->repeat_min || !nurex_unit_inside(tree, unit);
    nurex_edge edge;
    if (whole && stop->known && nurex_unit_edge(tree, unit, false, &edge)
        && nurex_edge_within(&edge, &stop->taken))
        return true;
    /* A letter under /i is only the same as itself. */
    if (unit->node->kind != NU_LITERAL)
        return false;
    if (stop->body->kind != NU_CHOICE) {
        const nurex_unit test = { stop->body, 0 };
        return (whole || test.node->kind == NU_LITERAL)
            && nurex_unit_covers(tree, &test, unit);
    }
    for (const nurex_node *arm = stop->body->first_child; arm; arm = arm->next) {
        const nurex_unit test = { arm->first_child, 0 };
        if ((whole || test.node->kind == NU_LITERAL)
            && nurex_unit_covers(tree, &test, unit))
            return true;
    }
    return false;
}

/* What a node does where the loop has stopped, as NU_STOP_ bits. */
static unsigned
S_nurex_at_stop(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                nurex_stop *stop)
{
    PERL_ARGS_ASSERT_NUREX_AT_STOP;

    if (!stop->steps || node->repeat_min > node->repeat_max || node->written_class)
        return 0;
    stop->steps--;
    if (!node->repeat_max)
        return NU_STOP_STAYS;

    unsigned does = 0;
    if (node->never)
        does = NU_STOP_FAILS | NU_STOP_STAYS;
    else switch (node->kind) {
        case NU_LITERAL:
        case NU_SET:
        case NU_POSIX:
        case NU_CLASS: {
            const nurex_unit unit = { node, 0 };
            if (nurex_is_units(node) && nurex_stop_takes(tree, stop, &unit))
                does = NU_STOP_FAILS | NU_STOP_STAYS;
            break;
        }
        case NU_ANCHOR:
            if (node->op != KEEPS && node->op != GPOS)
                does = NU_STOP_STAYS;
            break;
        case NU_BOUNDARY:
        case NU_ASSERTION:
            /* $ is one of these. What it tests is not looked at. */
            does = NU_STOP_STAYS;
            break;
        case NU_SEQUENCE:
            does = NU_STOP_STAYS;
            for (const nurex_node *part = node->first_child;
                 part && does == NU_STOP_STAYS; part = part->next)
                does = nurex_at_stop(tree, part, stop);
            break;
        case NU_CHOICE:
        case NU_CAPTURE:
        case NU_ATOMIC:
            if (node->first_child)
                does = NU_STOP_FAILS | NU_STOP_STAYS;
            for (const nurex_node *arm = node->first_child; arm && does; arm = arm->next)
                does &= nurex_at_stop(tree, arm, stop);
            break;
        default:
            break;
    }
    /* It can be left out. */
    if (!node->repeat_min)
        does &= ~NU_STOP_FAILS;
    return does;
}

/* The sequence that cannot match because of what is behind this loop, or
 * NULL. Go on behind a plain or atomic group that ends with the loop. */
static nurex_node *
S_nurex_dead_sequence(pTHX_ const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_DEAD_SEQUENCE;

    nurex_stop stop;
    if (!node->up || !nurex_loop_stop(tree, node, &stop))
        return NULL;
    for (;;) {
        for (const nurex_node *part = node->next; part; part = part->next) {
            const unsigned does = nurex_at_stop(tree, part, &stop);
            if (does & NU_STOP_FAILS)
                return node->up;
            if (!does)
                return NULL;
        }
        const nurex_node *group = node->up->up;
        if (!group || !group->up || group->quantified
            || (group->kind != NU_CHOICE && group->kind != NU_ATOMIC)
            || group->first_child != group->last_child)
            return NULL;
        node = group;
    }
}

/* Look at all nodes of an arm, as NU_ARM_ bits. A capture stays, since the
 * others are numbered after it and it can be called. So does a lookbehind,
 * since that it is too long is only found out later. */
static unsigned
S_nurex_arm_contents(const struct nurex_tree *tree, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_ARM_CONTENTS;

    unsigned contents = 0;
    for (U32 i = id + 1; i < tree->nodes[id]->after; i++) {
        const nurex_node *node = tree->nodes[i];
        switch (node->kind) {
            case NU_SET:
            case NU_POSIX:
            case NU_CLASS:
                if (node->fold_classes)
                    return NU_ARM_FIXED;
                break;
            case NU_LITERAL:
            case NU_CODEPOINT:
            case NU_LINEBREAK:
            case NU_GRAPHEME:
            case NU_SEQUENCE:
                break;
            case NU_CALL:
            case NU_VERB:
            case NU_EVAL:
                return NU_ARM_FIXED;
            case NU_ANCHOR:
                if (node->op == KEEPS || node->op == GPOS)
                    return NU_ARM_FIXED;
                /* FALLTHROUGH */
            case NU_BOUNDARY:
            case NU_CHOICE:
            case NU_ATOMIC:
                break;
            case NU_ASSERTION:
                if (nurex_is_lookbehind(node))
                    contents |= NU_ARM_HOLDS;
                break;
            default:
                contents |= NU_ARM_HOLDS;
                break;
        }
    }
    return contents;
}

/* Whether some way through a node is known to take a character. There is a
 * warning about a repeat of one that has none. A call must not recurse. */
static bool
S_nurex_consumes(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_CONSUMES;

    if (!node->repeat_max || node->repeat_max < node->repeat_min)
        return false;
    if (node->kind == NU_LITERAL)
        return cBOOL(NUREX_LITERAL(node).match_length);
    if (node->kind == NU_SET || node->kind == NU_POSIX || node->kind == NU_CLASS
        || node->kind == NU_CODEPOINT || node->kind == NU_LINEBREAK
        || node->kind == NU_GRAPHEME || node->kind == NU_WIDE_SEQUENCE
        || node->kind == NU_BACKREF)
        return true;
    if (node->kind == NU_ASSERTION
        || (node->kind == NU_CONDITIONAL
            && NUREX_REF(node).predicate == NU_DEFINE))
        return false;
    if (node->kind == NU_CALL)
        node = tree->nodes[tree->captures[NUREX_REF(node).target].node];
    for (const nurex_node *child = node->first_child; child; child = child->next)
        if (nurex_consumes(tree, child))
            return true;
    return false;
}

/* Whether a node is in a repeat, or in a group that a repeated call could
 * enter. If what is left there matches nothing, there would be a warning
 * about a repeat of nothing that the source does not have. */
static bool
S_nurex_in_repeat(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IN_REPEAT;

    for (; node; node = node->up)
        if (node->quantified || node->once
            || (node->kind == NU_CAPTURE && tree->features.calls))
            return true;
    return false;
}

/* Whether a group can do without one of its arms. */
static bool
S_nurex_arms_suffice(const struct nurex_tree *tree, const nurex_node *group,
                     const nurex_node *without)
{
    PERL_ARGS_ASSERT_NUREX_ARMS_SUFFICE;

    if (!nurex_in_repeat(tree, group))
        return true;
    for (const nurex_node *arm = group->first_child; arm; arm = arm->next)
        if (arm != without && nurex_consumes(tree, arm))
            return true;
    return false;
}

/* Take an arm out of its group. */
static void
S_nurex_drop_arm(pTHX_ struct nurex_tree *tree, nurex_node *arm, const char *why)
{
    PERL_ARGS_ASSERT_NUREX_DROP_ARM;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_OPTIMISE_MORE_r(re_printf(
        "  parse #%u [%u,%u) arm removed (%s)\n",
        (unsigned)arm->origin, (unsigned)arm->start, (unsigned)arm->end, why));
#ifdef DEBUGGING
    /* The printer would bring its text back. One of the bars beside it goes
     * along. */
    if (tree->spelling) {
        const U32 from = arm->prev ? arm->prev->end : arm->start;
        const U32 to = arm->prev ? arm->end : arm->next->start;
        memset(tree->spelling + from, NU_REMOVED, to - from);
    }
#else
    PERL_UNUSED_ARG(tree);
    PERL_UNUSED_ARG(why);
#endif
    nurex_detach(arm);
}

/* Make a sequence fail, with a class that has no members. Unlike (?!) that
 * has a width, so that a repeat around it is no repeat of nothing. With
 * 'keep' what the sequence has stays, behind it. */
static void
S_nurex_make_fail(pTHX_ struct nurex_tree *tree, nurex_node *sequence, bool keep)
{
    PERL_ARGS_ASSERT_NUREX_MAKE_FAIL;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_OPTIMISE_MORE_r(re_printf(
        "  parse #%u [%u,%u) made to fail (it cannot match)\n",
        (unsigned)sequence->origin, (unsigned)sequence->start,
        (unsigned)sequence->end));
    /* With an anchor in front the matcher does not try every place. */
    nurex_node *first = sequence->first_child;
    while (!sequence->up->up && first && first->kind == NU_ANCHOR
           && !first->quantified && !first->once)
        first = first->next;
    while (!keep && first) {
        nurex_node *next = first->next;
        nurex_detach(first);
        first = next;
    }

    nurex_node *fail = nurex_fold_new_node(tree, NU_SET, sequence);
    fail->literal_form = NU_LITERAL_CLASS;
    fail->written_class = true;
    NUREX_SET_ID(fail) = nurex_add_class(tree);
    resolved_regclass *set = &tree->classes[NUREX_SET_ID(fail)];
    Zero(set, 1, resolved_regclass);
    set->codepoints = new_invlist_(0);
    SAVEFREESV(set->codepoints);
    set->has_single_chars = true;

    nurex_append_child(sequence, fail);
    if (first) {
        nurex_detach(fail);
        fail->up = sequence;
        fail->prev = first->prev;
        fail->next = first;
        if (first->prev)
            first->prev->next = fail;
        else
            sequence->first_child = fail;
        first->prev = fail;
    }
#ifdef DEBUGGING
    tree->respelled = true;
#endif
}

/* The node that is matched after this one, inside of 'top'. */
static const nurex_node *
S_nurex_node_after(const nurex_node *node, const nurex_node *top)
{
    PERL_ARGS_ASSERT_NUREX_NODE_AFTER;

    while (node != top && !node->next)
        node = node->up->up;        /* The group around its sequence */
    return node == top ? NULL : node->next;
}

/* Whether unit number 'at' matches wherever this one of another way does.
 * Two letters of that way can be in one character, as in s{2}, which a class
 * takes as one: \w\w does not match a sharp s where s{2} does. So a class
 * can only stand for such a letter if there is nothing else beside it. */
static bool
S_nurex_leads_unit(pTHX_ const struct nurex_tree *tree, const nurex_unit *units,
                   unsigned count, unsigned at, const nurex_unit *unit)
{
    PERL_ARGS_ASSERT_NUREX_LEADS_UNIT;

    if (count > 1 && units[at].node->kind != NU_LITERAL) {
        UV letter;
        STRLEN step;
        if (unit->node->kind != NU_LITERAL) {
            if (unit->node->kind == NU_SET && nurex_fold_class_joins(unit->node))
                return false;
        }
        else if (unit->node->op != EXACT && unit->node->op != EXACT_NF
                 && (!nurex_unit_letter(tree, unit->node, unit->at, &letter, &step)
                     || nurex_fold_letter(letter) != NUREX_FOLD_NO_LETTER))
            return false;
    }
    return nurex_unit_covers(tree, &units[at], unit);
}

/* Whether some fold has this unit directly after the letter. */
static bool
S_nurex_unit_continues(pTHX_ const struct nurex_tree *tree, const nurex_unit *unit,
                       UV letter)
{
    PERL_ARGS_ASSERT_NUREX_UNIT_CONTINUES;

    const nurex_node *node = unit->node;
    UV next;
    STRLEN step;
    if (node->kind != NU_LITERAL)
        return node->kind == NU_SET && nurex_fold_class_joins(node);
    if (node->op == EXACT || node->op == EXACT_NF)
        return false;
    return !nurex_unit_letter(tree, node, unit->at, &next, &step)
        || nurex_fold_pair(letter, next);
}

/* Whether a way through 'top' can go on from this node with a letter that
 * some fold has directly after this one. What only looks at the position is
 * passed over, since a later pass can remove it. */
static bool
S_nurex_way_continues(pTHX_ const struct nurex_tree *tree, UV letter,
                      const nurex_node *node, const nurex_node *top,
                      unsigned *steps)
{
    PERL_ARGS_ASSERT_NUREX_WAY_CONTINUES;

    for (; node; node = nurex_node_after(node, top)) {
        if (!*steps)
            return true;
        --*steps;
        if (node->repeat_min > node->repeat_max)
            return false;
        if (!node->repeat_max)
            continue;
        switch (node->kind) {
            case NU_LITERAL:
            case NU_SET: {
                const nurex_unit unit = { node, 0 };
                if (node->kind == NU_LITERAL && !NUREX_LITERAL(node).match_length)
                    continue;
                if (nurex_unit_continues(tree, &unit, letter))
                    return true;
                break;
            }
            case NU_POSIX:
            case NU_CLASS:
                if (node->fold_classes)
                    return true;
                break;
            case NU_CODEPOINT:
            case NU_LINEBREAK:
            case NU_GRAPHEME:
                break;
            case NU_ANCHOR:
            case NU_BOUNDARY:
            case NU_ASSERTION:
                continue;
            case NU_CHOICE:
            case NU_CAPTURE:
            case NU_ATOMIC:
                for (const nurex_node *arm = node->first_child; arm; arm = arm->next) {
                    const nurex_node *first = arm->first_child ? arm->first_child
                                            : nurex_node_after(node, top);
                    if (nurex_way_continues(tree, letter, first, top, steps))
                        return true;
                }
                break;
            default:
                return true;
        }
        if (node->repeat_min)
            return false;
    }
    return false;
}

/* Whether every way through 'top' from this node on begins with these
 * units, beginning with number 'at'. No fold may lie across the end of the
 * units. (?>s|ss) is not s, since ss can take a sharp s and s can not, and
 * nothing else may be there to do it. */
static bool
S_nurex_leads(pTHX_ const struct nurex_tree *tree, const nurex_unit *units,
              unsigned count, unsigned at, const nurex_node *node,
              const nurex_node *top, unsigned *steps)
{
    PERL_ARGS_ASSERT_NUREX_LEADS;

    UV letter = 0;
    STRLEN last_step;
    const bool folds = count && units[count - 1].node->kind == NU_LITERAL
        && nurex_unit_letter(tree, units[count - 1].node, units[count - 1].at,
                             &letter, &last_step)
        && nurex_fold_letter(letter) != NUREX_FOLD_NO_LETTER;

    while (at < count) {
        if (!node || !*steps || node->repeat_min > node->repeat_max
            || node->written_class)
            return false;
        --*steps;
        if (nurex_is_units(node) && !node->quantified) {
            const U32 length = node->kind == NU_LITERAL
                             ? NUREX_LITERAL(node).match_length : 1;
            nurex_unit unit = { node, 0 };
            while (unit.at < length && at < count) {
                STRLEN step = 1;
                UV letter;
                if (node->kind == NU_LITERAL)
                    PERL_UNUSED_RESULT(nurex_unit_letter(tree, node, unit.at,
                                                         &letter, &step));
                if (!nurex_leads_unit(tree, units, count, at++, &unit))
                    return false;
                unit.at += (U32)step;
            }
            if (unit.at < length)
                return !folds || !nurex_unit_continues(tree, &unit, letter);
        }
        else if (nurex_is_unit(tree, node)) {
            /* More turns than the least begin with the same units if those
             * are all alike. */
            const nurex_unit unit = { node, 0 };
            for (unsigned i = at; i < count; i++)
                if (!nurex_leads_unit(tree, units, count, i, &unit))
                    return false;
            if (folds && node->repeat_max > count - at
                && nurex_unit_continues(tree, &unit, letter))
                return false;
            /* The least can be too few, and another number of turns is not. */
            if (folds && node->repeat_min < count - at
                && node->repeat_max >= count - at
                && nurex_way_continues(tree, letter, nurex_node_after(node, top),
                                       top, steps))
                return false;
            at += MIN(node->repeat_min, count - at);
        }
        else if ((node->kind == NU_CHOICE || node->kind == NU_ATOMIC)
                 && !node->quantified && node->first_child)
        {
            for (const nurex_node *arm = node->first_child; arm; arm = arm->next) {
                const nurex_node *first = arm->first_child ? arm->first_child
                                        : nurex_node_after(node, top);
                if (!nurex_leads(tree, units, count, at, first, top, steps))
                    return false;
            }
            return true;
        }
        else
            return false;
        node = nurex_node_after(node, top);
    }
    return !folds || !nurex_way_continues(tree, letter, node, top, steps);
}

/* Add the units of these siblings. The result is false if they are not all
 * letters and tests without a quantifier, or if there are too many. */
static bool
S_nurex_read_units(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                   nurex_unit *units, unsigned *count)
{
    PERL_ARGS_ASSERT_NUREX_READ_UNITS;

    for (; node; node = node->next) {
        if (!nurex_is_units(node) || node->quantified)
            return false;
        const U32 length = node->kind == NU_LITERAL
                         ? NUREX_LITERAL(node).match_length : 1;
        for (U32 at = 0; at < length; ) {
            STRLEN step = 1;
            UV letter;
            if (*count == NUREX_DEAD_STEPS
                || (node->kind == NU_LITERAL
                    && !nurex_unit_letter(tree, node, at, &letter, &step)
                    && node->op != EXACT && node->op != EXACT_NF))
                return false;
            units[*count].node = node;
            units[(*count)++].at = at;
            at += (U32)step;
        }
    }
    return true;
}

/* An atomic group keeps the first way through it. If that is only letters
 * and tests, and all others begin with the same ones, no other is ever
 * used: (?>a|ab) is a. So is the first alternative in (?>(?:|s+)ss), which
 * is ss. Return the group whose other arms can go, or NULL. */
static nurex_node *
S_nurex_first_way(pTHX_ const struct nurex_tree *tree, nurex_node *atomic)
{
    PERL_ARGS_ASSERT_NUREX_FIRST_WAY;

    nurex_node *group = atomic;
    const nurex_node *rest = NULL;
    if (atomic->first_child && atomic->first_child == atomic->last_child) {
        group = atomic->first_child->first_child;
        if (!group || group->kind != NU_CHOICE || group->quantified || group->once
            || group->written_class)
            return NULL;
        rest = group->next;
    }
    if (!group->first_child || group->first_child == group->last_child)
        return NULL;

    nurex_unit units[NUREX_DEAD_STEPS];
    unsigned count = 0;
    if (!nurex_read_units(tree, group->first_child->first_child, units, &count)
        || !nurex_read_units(tree, rest, units, &count))
        return NULL;
    if (!count && nurex_in_repeat(tree, atomic))
        return NULL;

    unsigned steps = NUREX_DEAD_STEPS;
    for (const nurex_node *arm = group->first_child->next; arm; arm = arm->next) {
        const nurex_node *first = arm->first_child ? arm->first_child
                                : group == atomic ? NULL
                                : nurex_node_after(group, atomic);
        if (!nurex_leads(tree, units, count, 0, first, atomic, &steps))
            return NULL;
    }
    return group;
}

static bool
S_nurex_in_lookbehind(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IN_LOOKBEHIND;

    for (; node; node = node->up)
        if (nurex_is_lookbehind(node))
            return true;
    return false;
}

/* Whether a group that is called has a call in it. That can recurse, and
 * the program dies if it does so without taking anything. Whether it gets
 * there depends on what else is known about the pattern. */
static bool
S_nurex_can_recurse(const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_CAN_RECURSE;

    U32 calls[16];
    unsigned count = 0;
    for (U32 i = 0; i < tree->count; i++) {
        if (tree->nodes[i]->kind != NU_CALL)
            continue;
        if (count == C_ARRAY_LENGTH(calls))
            return true;
        calls[count++] = i;
    }
    for (unsigned i = 0; i < count; i++) {
        const U32 target = NUREX_REF(tree->nodes[calls[i]]).target;
        if (!target)
            return true;
        const U32 group = tree->captures[target].node;
        for (unsigned j = 0; j < count; j++)
            if (calls[j] > group && calls[j] < tree->nodes[group]->after)
                return true;
    }
    return false;
}

/* The instructions that warn about the locale when they are run, as regexec.c
 * has them under CHECK_AND_WARN_PROBLEMATIC_LOCALE_ and the checks for a wide
 * character. A new instruction with such a check belongs here. */
PERL_STATIC_INLINE bool
S_nurex_op_warns_of_locale(const U8 op)
{
    switch (op) {
        case EXACTL: case EXACTFL: case EXACTFLU8:
        case REFFL: case REFFLN:
        case BOUNDL: case NBOUNDL:
        case POSIXL: case NPOSIXL:
        case ANYOFL: case ANYOFPOSIXL:
            return true;
        default:
            return false;
    }
}

/* Matching can die if a property turns out not to exist, or run a sub that
 * defines it. There are warnings about the locale, and about a property and
 * a code point above Unicode. Whether a match gets there depends on the
 * whole pattern. contains_locale is set for the classes and for some of the
 * other instructions, so each node is asked as well. */
static bool
S_nurex_reports_in_match(const RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_REPORTS_IN_MATCH;

    const struct nurex_tree *tree = pRExC_state->nurex;
    if (RExC_contains_locale)
        return true;
    for (U32 i = 0; i < tree->set_count; i++)
        if (tree->classes[i].runtime_defns
            || (tree->classes[i].flags & ANYOF_WARN_SUPER__shared))
            return true;
    for (U32 i = 0; i < tree->count; i++)
        if (S_nurex_op_warns_of_locale(tree->nodes[i]->op))
            return true;
    return false;
}

/* s*+ takes every s that there is, so s*+ss can never match. An alternative
 * that has such a part is taken out, and one that has to stay is made to
 * fail. The same goes for alternatives of an atomic group that are never
 * reached. See S_nurex_first_way().
 *
 * Under /i this is about letters, as in regcomp_nurex_fold.inc, and has to
 * come before that brings them together. By the letters s*+ss does not
 * match a sharp s, and (?:s*+ss|s){2} matches one because it is s{2}.
 *
 * A verb or a code block can see that an alternative was tried, so nothing
 * is done in a pattern with one. No error or warning may be lost either, so
 * one that can have others later is left alone too. A lookbehind that is
 * too long is an error wherever it is. It stays, and so does what is in it.
 * Return whether anything was found. With 'ask' the tree is not changed. In
 * the output of re::optimize nothing can be made to fail, since that has no
 * text in the source. */
static bool
S_nurex_drop_dead(pTHX_ RExC_state_t *pRExC_state, bool ask)
{
    PERL_ARGS_ASSERT_NUREX_DROP_DEAD;

    struct nurex_tree *tree = pRExC_state->nurex;
    const bool lookbehind = cBOOL(RExC_seen & REG_LOOKBEHIND_SEEN);
    bool changed = false;
    if (tree->features.calls && (lookbehind || nurex_can_recurse(tree)))
        return false;
    if (nurex_reports_in_match(pRExC_state))
        return false;
    /* A pattern that repeats nothing is left as it is. */
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if ((node->quantified || node->once)
            && node->repeat_min <= node->repeat_max
            && !nurex_consumes(tree, node))
            return false;
    }

    /* Last first, so that what is inside a group is done before it. A
     * sequence is marked by something inside it, and comes later. */
    for (U32 i = tree->count; i-- > 0; ) {
        nurex_node *node = tree->nodes[i];
        nurex_node *dead = nurex_dead_sequence(tree, node);
        if (dead && !(lookbehind && nurex_in_lookbehind(dead)))
            dead->never = true;

        if (!NUREX_PENDING_FOLD(tree) && node->kind == NU_ATOMIC
            && !(lookbehind && nurex_in_lookbehind(node))) {
            nurex_node *group = nurex_first_way(tree, node);
            unsigned contents = 0;
            for (U32 id = group ? i + 1 : 0;
                 id && id < node->after; id++)
                if (tree->nodes[id]->up == group && tree->nodes[id]->prev)
                    contents |= nurex_arm_contents(tree, id);
            if (group && !contents) {
                if (ask)
                    return true;
                while (group->first_child != group->last_child)
                    nurex_drop_arm(tree, group->last_child,
                                   "the first one always matches");
                if (!NUREX_IS_OUTPUT(tree)) {
                    /* It has one way, so there is nothing to keep it to. */
                    node->kind = NU_CHOICE;
                    if (node->quantified)
                        tree->features.group_repeat = true;
#ifdef DEBUGGING
                    tree->respelled = true;
#endif
                }
                changed = true;
            }
        }

        if (node->kind == NU_SEQUENCE && node->never && node->up) {
            nurex_node * const group = node->up;
            const unsigned contents = nurex_arm_contents(tree, i);
            if (contents & NU_ARM_FIXED) {
                node->never = false;
                continue;
            }
            if (ask)
                return true;
            if (!contents && group->first_child != group->last_child
                && (group->kind == NU_CHOICE || group->kind == NU_CAPTURE
                    || group->kind == NU_ATOMIC)
                && nurex_arms_suffice(tree, group, node))
            {
                nurex_drop_arm(tree, node, "it cannot match");
                changed = true;
            }
            else if (!NUREX_IS_OUTPUT(tree)) {
                nurex_make_fail(tree, node, cBOOL(contents));
                changed = true;
            }
        }
        else if ((node->kind == NU_CHOICE || node->kind == NU_CAPTURE
                  || node->kind == NU_ATOMIC) && node->up && node->first_child)
        {
            const nurex_node *arm = node->first_child;
            while (arm && arm->never)
                arm = arm->next;
            if (!arm) {
                node->never = true;
                if (node->repeat_min && node->repeat_min <= node->repeat_max
                    && node->up->kind == NU_SEQUENCE)
                    node->up->never = true;
            }
        }
    }
    if (changed)
        nurex_renumber(tree);
    return changed;
}

/* For example, turn (?:cat|dog)s into (?:cats|dogs). Copy only
 * as much of the following literal as the arms can use and leave
 * any remainder after the choice. The arm order stays the same. */
static void
S_nurex_distribute_words(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_DISTRIBUTE_WORDS;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    const U32 count = tree->count;
    for (U32 i = 0; i < count; i++) {
        nurex_node *choice = tree->nodes[i];
        if (choice->kind != NU_CHOICE || choice->quantified || !choice->up
            || choice->up->kind != NU_SEQUENCE || choice->absorbed)
            continue;
        nurex_node *tail = nurex_live_sibling(choice->next);
        if (!tail || !nurex_plain_word(tail))
            continue;

        /* Every arm must be one plain word. */
        U32 arms = 0;
        STRLEN shortest = STRLEN_MAX, longest = 0;
        nurex_node *arm;
        for (arm = choice->first_child; arm; arm = arm->next) {
            nurex_node *word = arm->kind == NU_SEQUENCE
                             ? nurex_live_sibling(arm->first_child) : NULL;
            if (!word || !nurex_plain_word(word)
                || nurex_live_sibling(word->next))
                break;
            const STRLEN len = NUREX_LITERAL(word).match_length;
            shortest = MIN(shortest, len);
            longest = MAX(longest, len);
            arms++;
        }
        if (arm || arms < 2 || arms > NUREX_DISTRIBUTE_ARMS
            || shortest >= NUREX_DISTRIBUTE_BYTES)
            continue;

        /* Take whole characters from the front of the tail. */
        const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(tail);
        const STRLEN tail_len = NUREX_LITERAL(tail).match_length;
        STRLEN take = MIN(tail_len, NUREX_DISTRIBUTE_BYTES - shortest);
        while (tree->utf8 && take < tail_len && UTF8_IS_CONTINUATION(text[take]))
            take++;
        if (longest + take > U8_MAX)
            continue;

        /* The words are not next to the tail in the pool, so each
         * extended word needs a fresh copy. */
        STRLEN needed = 0;
        for (arm = choice->first_child; arm; arm = arm->next)
            needed += NUREX_LITERAL(nurex_live_sibling(arm->first_child)).match_length
                    + take;
        if (needed > U32_MAX - tree->used)
            continue;
        if (tree->used + needed > tree->literal_capacity) {
            const U32 capacity = tree->used + (U32)needed;
            char *literals;
            Newx(literals, capacity, char);
            SAVEFREEPV(literals);
            Copy(tree->literals, literals, tree->used, char);
            tree->literals = literals;
            tree->literal_capacity = capacity;
        }
        for (arm = choice->first_child; arm; arm = arm->next) {
            nurex_node *word = nurex_live_sibling(arm->first_child);
            const U16 len = NUREX_LITERAL(word).match_length;
            char *to = tree->literals + tree->used;
            Copy(tree->literals + NUREX_OFFSET(word), to, len, char);
            Copy(tree->literals + NUREX_OFFSET(tail), to + len, take, char);
            NUREX_OFFSET(word) = tree->used;
            NUREX_LITERAL(word).match_length = len + (U16)take;
            tree->used += len + (U32)take;
        }
        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u gives %u byte%s to each word of parse #%u\n",
            (unsigned)tail->origin, (unsigned)take, take == 1 ? "" : "s",
            (unsigned)choice->origin));

        /* What is left of the tail stays where it was. A tail with
         * nothing left goes the way of a literal joined to its
         * neighbour. */
        NUREX_OFFSET(tail) += (U32)take;
        NUREX_LITERAL(tail).match_length = (U16)(tail_len - take);
        if (take == tail_len)
            tree->features.joined = true;
        else if (NUREX_LITERAL(tail).length > NUREX_LITERAL(tail).match_length)
            NUREX_LITERAL(tail).length = NUREX_LITERAL(tail).match_length;
        NUREX_AST_EDIT(tree, (aTHX_ tree, "#%u gives %u byte%s to each word of #%u",
                              (unsigned)tail->origin, (unsigned)take, take == 1 ? "" : "s",
                              (unsigned)choice->origin));
    }
}

/* (*fold_break) only has to keep the literals beside it apart, and that is
 * settled once they have been joined. Without its node the matcher and the
 * search planner have nothing to step over. */
static void
S_nurex_drop_breaks(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_DROP_BREAKS;

    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *node = tree->nodes[i];
        if (node->kind == NU_BOUNDARY && NUREX_BOUNDARY(node) == NU_FOLD_BREAK)
            nurex_detach(node);
    }
#ifdef DEBUGGING
    tree->index_current = false;
#endif
    nurex_index_tree(tree);
#ifdef DEBUGGING
    tree->index_current = true;
#endif
}

static bool
S_nurex_fold_class_run_atom(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_CLASS_RUN_ATOM;

    return node && node->kind == NU_SET && node->fold_classes && !node->quantified
        && node->fold_charset != REGEX_ASCII_MORE_RESTRICTED_CHARSET
        && tree->classes[NUREX_SET_ID(node)].folded_letters;
}

static bool
S_nurex_class_run_depends(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_CLASS_RUN_DEPENDS;

    return node->fold_charset == REGEX_DEPENDS_CHARSET
        && !tree->utf8 && !tree->promote_unicode;
}

/* At each place in a stretch of classes, record which characters can take
 * two or three of its letters. Every edge goes to a later place in the same
 * stretch, so the emitter can share the continuation. */
static void
S_nurex_plan_fold_class_runs(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_FOLD_CLASS_RUNS;

    bool changed = false;
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *first = tree->nodes[i];
        if (!S_nurex_fold_class_run_atom(tree, first)
            || !S_nurex_fold_class_run_atom(tree, first->next))
            continue;

        U32 count = 0;
        const bool depends = S_nurex_class_run_depends(tree, first);
        const nurex_node *part = first;
        while (S_nurex_fold_class_run_atom(tree, part)
               && S_nurex_class_run_depends(tree, part) == depends)
        {
            count++;
            part = part->next;
        }
        if (count < 2)
            continue;
        nurex_fold_class_step *steps;
        Newxz(steps, count, nurex_fold_class_step);
        SAVEFREEPV(steps);
        for (U32 j = 0; j < count; j++) {
            const nurex_node *node = tree->nodes[i + j];
            assert(node->up == first->up);
            steps[j].base = NUREX_SET_ID(node);
            steps[j].one = tree->classes[steps[j].base].folded_letters;
        }

        U32 next = 0, after_next = 0, third = 0;
        bool shares = false;
        for (U32 j = count; j-- > 0; ) {
            nurex_fold_class_step *step = &steps[j];
            for (U32 k = 0; k < C_ARRAY_LENGTH(Multi_char_folds); k++) {
                const U32 *row = Multi_char_folds[k];
                const U32 width = row[3] == NUREX_FOLD_NO_LETTER ? 2 : 3;
                if (width > count - j)
                    continue;
                U32 n = 0;
                while (n < width && invlist_contains_cp_(steps[j + n].one,
                                          Multi_char_fold_letters[row[n + 1]]))
                    n++;
                if (n == width) {
                    SV **const set = width == 2 ? &step->two : &step->three;
                    *set = add_cp_to_invlist(*set, row[0]);
                }
            }
            U32 min = next + 1;
            if (step->two) {
                SAVEFREESV(step->two);
                min = MIN(min, after_next + 1);
                shares = true;
            }
            if (step->three) {
                SAVEFREESV(step->three);
                min = MIN(min, third + 1);
                shares = true;
            }
            third = after_next;
            after_next = next;
            next = min;
        }
        if (shares) {
            first->kind = NU_FOLD_CLASS_RUN;
            first->literal_form = NU_LITERAL_BYTES;
            first->end = tree->nodes[i + count - 1]->end;
            NUREX_FOLD_CLASS_RUN(first).steps = steps;
            NUREX_FOLD_CLASS_RUN(first).count = count;
            NUREX_FOLD_CLASS_RUN(first).min = next;
            for (U32 j = 1; j < count; j++)
                nurex_detach(tree->nodes[i + j]);
            changed = true;
        }
        i += count - 1;
    }
    if (changed) {
#ifdef DEBUGGING
        tree->index_current = false;
#endif
        nurex_index_tree(tree);
#ifdef DEBUGGING
        tree->index_current = true;
#endif
    }
}

typedef struct {
    nurex_fold_edge first, last;
    nurex_fold_edge body_first, body_last;
    nurex_fold_edge accept; /* What can come before an (*ACCEPT) in it */
    bool needs_pending;
} nurex_pending_edge;

typedef struct {
    nurex_fold_edge first, last;
    U32 previous;
} nurex_pending_context;

static void
S_nurex_pending_literal_edge(pTHX_ nurex_fold_edge *edge, UV cp, bool last,
                                  bool restricted)
{
    if (isASCII(cp))
        cp = toFOLD(cp);
    else {
        U8 folded[UTF8_MAXBYTES_CASE + 1];
        STRLEN bytes;
        cp = fold_for_compiling(cp, folded, &bytes, FOLD_FLAGS_FULL
                              | (restricted ? FOLD_FLAGS_NOMIX_ASCII : 0));
        if (last) {
            const U8 *p = folded + bytes - 1;
            while (p > folded && UTF8_IS_CONTINUATION(*p))
                p--;
            cp = valid_utf8_to_uv(p, NULL);
        }
    }

    if (restricted && nurex_letter_thirds(cp, true) != 1)
        return;
    /* The Unicode planning table has ss where /aa uses two long s's.
     * The matcher keeps the tables distinct when it reads the subject. */
    if (restricted && cp == LATIN_SMALL_LETTER_LONG_S)
        cp = 's';
    const U32 letter = nurex_fold_letter(cp);
    if (letter != NUREX_FOLD_NO_LETTER)
        NUREX_FOLD_ADD(edge->letters, letter);
}

static bool
S_nurex_pending_position_barrier(const nurex_node *node)
{
    return node->kind == NU_CAPTURE || node->kind == NU_ASSERTION
        || node->kind == NU_SCRIPT_RUN
        || NUREX_FOLD_BRACKET_BARRIER(node);
}

/* An atomic script run is a run around an atomic group. The group commits
 * wherever its body ends, and the run needs a whole character after that. */
static bool
S_nurex_pending_atomic_run(const nurex_node *node)
{
    return node->kind == NU_SCRIPT_RUN && NUREX_ATOMIC_RUN(node);
}

static bool
S_nurex_pending_commits(const nurex_node *node)
{
    return node->kind == NU_ATOMIC || node->quantifier_mode == NU_POSSESSIVE
        || S_nurex_pending_atomic_run(node);
}

/* An (*ACCEPT) can leave an atomic group part way through a fold, unless it
 * has to close a capture or check a script run on the way out. */
static bool
S_nurex_accept_ends_atomic(const struct nurex_tree *tree, U32 id)
{
    for (; id; id = tree->nodes[id]->parent) {
        const nurex_node *node = tree->nodes[id];
        if (S_nurex_pending_atomic_run(node))
            return true;
        if (S_nurex_pending_position_barrier(node))
            return false;
        if (S_nurex_pending_commits(node))
            return true;
    }
    return false;
}

/* A fold can get to this break, so it stays, and so do the arms and groups
 * that would go with it. An arm beside it can be the way around it. */
static void
S_nurex_keep_break(nurex_node *node)
{
    for (;;) {
        node->droppable = false;
        nurex_node * const group = node->up->up;
        for (nurex_node *arm = group->first_child; arm; arm = arm->next)
            arm->droppable = false;
        if (!group->droppable)
            break;
        node = group;
    }
}

/* Find which first and last letters can reach each node's edges. A fast
 * loop needs whole characters at its edges, between iterations, and
 * when it takes the empty path. */
static void
S_nurex_pending_mark_apart(pTHX_ const struct nurex_tree *tree,
                        const nurex_pending_edge *edges,
                        const nurex_fold_edge *commit_end)
{
    nurex_pending_context *around;
    Newxz(around, tree->count, nurex_pending_context);
    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        nurex_fold_edge before = around[id].last;
        nurex_fold_edge after = around[id].first;
        const nurex_fold_edge *first = &edges[id].body_first;
        const nurex_fold_edge *last = &edges[id].body_last;
        const bool barrier = S_nurex_pending_position_barrier(node);
        /* A call can come to a group, or to the whole pattern, from inside
         * a fold, and can leave it there. */
        const bool called = tree->features.calls && (!id || node->kind == NU_CAPTURE);
        /* Any remainder can reach a commit. If the rest of the pattern
         * fails there, the path must still have made that choice. */
        if (!barrier && S_nurex_pending_commits(node))
            after = nurex_fold_either(after, commit_end);
        const bool alone = !nurex_fold_meet(&before, first)
            && !nurex_fold_meet(last, &after)
            && (!edges[id].first.empty || !nurex_fold_meet(&before, &after));
        const bool own = node->repeat_max > 1 && nurex_fold_meet(last, first);
        if (node->droppable && node->kind == NU_BOUNDARY
            && nurex_fold_meet(&before, &after))
            S_nurex_keep_break(node);
        node->pending_fold_apart = alone && !own && !called;
        node->pending_fold_own = alone && own && !called;

        if (called) {
            before = after = *commit_end;
        }
        else if (barrier) {
            Zero(&before, 1, nurex_fold_edge);
            Zero(&after, 1, nurex_fold_edge);
            if (S_nurex_pending_atomic_run(node))
                after = *commit_end;
        }
        else if (node->repeat_max > 1) {
            before = nurex_fold_either(before, last);
            after = nurex_fold_either(after, first);
        }

        U32 previous = 0;
        for (U32 child = id + 1; child < node->after; child = tree->nodes[child]->after) {
            around[child].first = after;
            around[child].last = before;
            if (node->kind == NU_SEQUENCE) {
                before = nurex_fold_before(edges[child].last, &before);
                around[child].previous = previous;
                previous = child;
            }
        }
        for (U32 child = previous; child; child = around[child].previous) {
            around[child].first = after;
            after = nurex_fold_before(edges[child].first, &after);
        }
    }
    Safefree(around);
}

/* A class with one member above U+FF is a literal whose opcode says that
 * the subject has to be UTF-8. Its text is that of the opcode without. */
static U16
S_nurex_pending_literal_op(const nurex_node *node)
{
    switch (node->op) {
        case EXACT_REQ8:
            return EXACT;
        case EXACT_NF_REQ8:
            return EXACT_NF;
        case EXACTFU_REQ8:
            return EXACTFU;
        default:
            return node->op;
    }
}

/* What to look for beside a letter that can begin or go on with a fold. Each
 * of the last three includes the one before it. */
enum nurex_fold_search {
    NU_FOLD_ALL,        /* Text with the rest of the fold, and any verb */
    NU_FOLD_NAMES,      /* A verb with a name, which $REGERROR can show */
    NU_FOLD_COMMITS,    /* ... or a (*COMMIT), which ends the search */
    NU_FOLD_PRUNES,     /* ... or a (*PRUNE), which ends the attempt */
    NU_FOLD_THENS       /* ... or a (*THEN), which ends an alternative */
};

/* Find the calls that can lead back to themselves inside a fold, over pieces
 * that take nothing. Each of them dies with "Infinite recursion in regex" if a
 * match comes to it with the rest of a character, so that has to happen. No
 * way inside a fold goes into a capture or a lookaround, or over a boundary.
 *
 * This takes away each node from which no way goes on, as
 * S_nurex_plan_dying_calls does. left[] counts the ways, and what still has
 * one at the end can get to such a cycle. */
static bool
S_nurex_pending_dying_calls(pTHX_ const struct nurex_tree *tree,
                          const nurex_pending_edge *edges, U32 *left)
{
    const U32 count = tree->count;
    U32 *first_call;            /* The calls to each group, as linked lists */
    U32 *next_call;
    U32 *queue;
    bool *leads;                /* The parent can begin with it */
    U32 queued = 0;
    Newxz(first_call, count, U32);
    Newxz(next_call, count, U32);
    Newx(queue, count, U32);
    Newxz(leads, count, bool);
    Zero(left, count, U32);

    for (U32 id = 0; id < count; id++) {
        const nurex_node *node = tree->nodes[id];
        if (node->kind == NU_CALL) {
            const U32 target = NUREX_REF(node).target;
            const U32 body = target ? tree->captures[target].node : 0;
            next_call[id] = first_call[body];
            first_call[body] = id;
            left[id]++;
        }
        for (U32 child = id + 1; child < node->after; child = tree->nodes[child]->after) {
            const nurex_node *piece = tree->nodes[child];
            if (piece->repeat_max && !S_nurex_pending_position_barrier(piece)) {
                leads[child] = true;
                left[id]++;
            }
            if (node->kind == NU_SEQUENCE && !edges[child].first.empty)
                break;
        }
    }
    for (U32 id = 0; id < count; id++)
        if (!left[id])
            queue[queued++] = id;
    while (queued) {
        const U32 id = queue[--queued];
        if (leads[id] && !--left[tree->nodes[id]->parent])
            queue[queued++] = tree->nodes[id]->parent;
        for (U32 call = first_call[id]; call; call = next_call[call])
            if (!--left[call])
                queue[queued++] = call;
    }

    bool found = false;
    for (U32 id = 0; id < count && !found; id++)
        found = left[id] && tree->nodes[id]->kind == NU_CALL;
    Safefree(leads);
    Safefree(queue);
    Safefree(next_call);
    Safefree(first_call);
    return found;
}

/* The generated table includes both adjacent pairs of every three-letter
 * fold. A pair across an edge is enough to enable the matcher, even when
 * it is not itself a complete fold. In a short pattern nothing can take the
 * rest of a fold. There, ask only whether a verb that makes a difference can
 * be reached inside a fold, without reaching a boundary.
 *
 * A call has the letters that a called group can begin and end with. One set
 * for all of them is enough: a first pass, in which a call has no letters and
 * can be empty, finds those that stand in the groups themselves, and a group
 * that begins or ends with a call can only add letters of the same set. The
 * second pass uses them, and what the first found of each group that can't be
 * empty. A call that can die counts as a verb does, which needs a third. */
static bool
S_nurex_find_pending_folds(pTHX_ const struct nurex_tree *tree,
                          enum nurex_fold_search search)
{
    const bool verbs_only = search != NU_FOLD_ALL;
    /* Without a pending fold a search can leave out an attempt that would
     * run a block, so any letter counts for the calls of such a pattern. */
    const bool any_letter = tree->features.calls && tree->search.has_code;

    /* The parser can split a folded word at a source character such
     * as sharp s. Literal joining puts it back into one EXACTFU, so
     * no remainder can cross a node boundary in the emitted program. */
    if (tree->features.literals == tree->count - 2 && tree->used <= U8_MAX
        && !tree->features.quantifiers)
    {
        U32 i = 2;
        for (; i < tree->count; i++) {
            const nurex_node *word = tree->nodes[i];
            if (word->kind != NU_LITERAL || !word->full_fold
                || word->written_class || word->pending_fold_bracket
                || nurex_join_op(word->op) != EXACTFU)
                break;
        }
        if (i == tree->count)
            return false;
    }

    nurex_fold_edge commit_end = { 0 };
    memset(commit_end.letters, 0xFF, sizeof(commit_end.letters));
    nurex_pending_edge *edges;
    Newxz(edges, tree->count, nurex_pending_edge);
    bool has_letters = false;
    nurex_fold_edge call_first = { 0 }, call_last = { 0 };
    call_first.empty = call_last.empty = true;
    if (any_letter)
        call_first = call_last = nurex_fold_either(call_first, &commit_end);
    unsigned call_pass = tree->features.calls && !any_letter ? 1 : 0;
    U32 *dying = NULL;
  again:
    for (U32 id = tree->count; id-- > 0; ) {
        const nurex_node *node = tree->nodes[id];
        nurex_pending_edge edge = { 0 };
        const bool restricted = node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET;
        if (node->kind == NU_LITERAL) {
            const U8 * const text = (const U8 *)tree->literals + NUREX_OFFSET(node);
            const U32 len = NUREX_LITERAL(node).match_length;
            const U16 op = S_nurex_pending_literal_op(node);
            const bool aa = op == EXACTFAA || op == EXACTFAA_NO_TRIE;
            edge.first.empty = edge.last.empty = !len;
            if (len && node->full_fold
                && (op == EXACTF || op == EXACTFU || op == EXACTFUP || aa))
            {
                const U8 *last = text + len - 1;
                if (tree->utf8) {
                    while (last > text && UTF8_IS_CONTINUATION(*last))
                        last--;
                }
                S_nurex_pending_literal_edge(aTHX_ &edge.first,
                    tree->utf8 ? valid_utf8_to_uv(text, NULL) : *text, false, aa);
                S_nurex_pending_literal_edge(aTHX_ &edge.last,
                    tree->utf8 ? valid_utf8_to_uv(last, NULL) : *last, true, aa);
            }
        }
        else if (node->kind == NU_WIDE_SEQUENCE
                 && !(NUREX_WIDE_SEQUENCE(node).flags & ~FOLDEQ_UTF8_NOMIX_ASCII)) {
            const U8 *first = (const U8 *)SvPVX(NUREX_WIDE_SEQUENCE(node).text);
            const U8 *end = first + SvCUR(NUREX_WIDE_SEQUENCE(node).text);
            const U8 *last = utf8_hop_back(end, -1, first);
            const bool aa = cBOOL(NUREX_WIDE_SEQUENCE(node).flags);
            S_nurex_pending_literal_edge(aTHX_ &edge.first, valid_utf8_to_uv(first, NULL), false, aa);
            S_nurex_pending_literal_edge(aTHX_ &edge.last, valid_utf8_to_uv(last, NULL), true, aa);
        }
        else if (node->kind == NU_CODEPOINT && node->op == FOLDCHAR) {
            S_nurex_pending_literal_edge(aTHX_ &edge.first, NUREX_TEXT(node).codepoint, false, restricted);
            S_nurex_pending_literal_edge(aTHX_ &edge.last, NUREX_TEXT(node).codepoint, true, restricted);
        }
        else if (node->kind == NU_SET) {
            S_nurex_pending_class_letters(aTHX_ node, &tree->classes[NUREX_SET_ID(node)],
                                          edge.first.letters);
            edge.last = edge.first;
        }
        else if (node->kind == NU_VERB
                 && (NUREX_VERB(node) == NU_PRUNE || NUREX_VERB(node) == NU_COMMIT
                     || NUREX_VERB(node) == NU_THEN
                     || (NUREX_VERB(node) == NU_SKIP && NUREX_LABEL(node))))
        {
            /* These only cut, so a fold goes over them. A (*SKIP:name) goes
             * back to where the mark is. A path that gets here inside a fold
             * makes the cut, whatever comes after. */
            const U8 verb = NUREX_VERB(node);
            if (!verbs_only || NUREX_LABEL(node)
                || search >= (verb == NU_COMMIT ? NU_FOLD_COMMITS
                              : verb == NU_PRUNE ? NU_FOLD_PRUNES : NU_FOLD_THENS))
                edge.first = commit_end;
            edge.first.empty = edge.last.empty = true;
        }
        else if (node->kind == NU_VERB && NUREX_VERB(node) == NU_ACCEPT) {
            /* What follows the group or the call that this ends is next.
             * An atomic group is committed too, whatever that is. A name is
             * noted even if the ACCEPT cannot end anything there. */
            edge.accept.empty = S_nurex_accept_ends_atomic(tree, id);
            if (edge.accept.empty || tree->features.calls || NUREX_LABEL(node))
                edge.first = commit_end;
        }
        else if (node->kind == NU_BOUNDARY && node->droppable) {
            /* Look for the folds that would go over it. */
            edge.first.empty = edge.last.empty = true;
        }
        else if (node->kind == NU_CALL) {
            const U32 target = NUREX_REF(node).target;
            edge.first = call_first;
            edge.last = call_last;
            if (call_pass > 1 && !tree->features.accepts) {
                edge.first.empty = edge.last.empty =
                    edges[target ? tree->captures[target].node : 0].body_first.empty;
            }
            if (dying && dying[id])
                edge.first = nurex_fold_either(edge.first, &commit_end);
        }
        else if (node->kind == NU_SEQUENCE) {
            edge.first.empty = edge.last.empty = true;
            for (U32 child = id + 1; child < node->after; child = tree->nodes[child]->after) {
                const nurex_pending_edge *next = &edges[child];
                const nurex_fold_edge accept = nurex_fold_before(next->accept, &edge.last);
                edge.needs_pending |= next->needs_pending || nurex_fold_meet(&edge.last, &next->first);
                edge.accept = nurex_fold_either(edge.accept, &accept);
                edge.first = nurex_fold_before(edge.first, &next->first);
                edge.last = nurex_fold_before(next->last, &edge.last);
            }
        }
        else {
            for (U32 child = id + 1; child < node->after; child = tree->nodes[child]->after) {
                const nurex_pending_edge *next = &edges[child];
                edge.first = nurex_fold_either(edge.first, &next->first);
                edge.last = nurex_fold_either(edge.last, &next->last);
                edge.accept = nurex_fold_either(edge.accept, &next->accept);
                edge.needs_pending |= next->needs_pending;
            }
            /* The arm for a condition that fails can be left out. */
            if (node->kind == NU_CONDITIONAL)
                edge.first.empty = edge.last.empty = true;
        }

        if (node->kind == NU_LITERAL || node->kind == NU_SET
            || node->kind == NU_CODEPOINT || node->kind == NU_WIDE_SEQUENCE)
        {
            for (U32 i = 0; i < C_ARRAY_LENGTH(edge.first.letters); i++)
                has_letters |= edge.first.letters[i] || edge.last.letters[i];
        }

        /* In the check for verbs, only those supply a first letter. The
         * last letters still describe text that can reach them. */
        if (verbs_only && !node->first_child && node->kind != NU_VERB)
            Zero(edge.first.letters, C_ARRAY_LENGTH(edge.first.letters), U32);

        /* An (*ACCEPT) can end a later iteration before it matches anything. */
        if (edge.accept.empty && node->repeat_max > 1)
            edge.accept = nurex_fold_either(edge.accept, &edge.last);
        if (S_nurex_pending_commits(node)) {
            edge.last = nurex_fold_either(edge.last, &edge.accept);
            edge.accept = (nurex_fold_edge){ 0 };
        }
        edge.body_first = edge.first;
        edge.body_last = edge.last;
        if (S_nurex_pending_atomic_run(node))
            edge.needs_pending |= nurex_fold_meet(&edge.last, &commit_end);
        if (!node->repeat_max) {
            /* A call can run the group, so keep what is known of the body. */
            edge.first = edge.last = edge.accept = (nurex_fold_edge){ 0 };
            edge.needs_pending &= tree->features.calls && !any_letter;
        }
        if (S_nurex_pending_position_barrier(node))
            edge.first = edge.last = (nurex_fold_edge){ 0 };
        else if (node->repeat_max > 1)
            edge.needs_pending |= nurex_fold_meet(&edge.last, &edge.first);
        if (S_nurex_pending_commits(node))
            edge.needs_pending |= nurex_fold_meet(&edge.last, &commit_end);
        edge.first.empty |= !node->repeat_min;
        edge.last.empty |= !node->repeat_min;
        edges[id] = edge;
    }
    if (call_pass == 1) {
        for (U32 id = 1; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            if (node->kind != NU_CALL)
                continue;
            const U32 target = NUREX_REF(node).target;
            const nurex_pending_edge *body = &edges[target ? tree->captures[target].node : 0];
            call_first = nurex_fold_either(call_first, &body->body_first);
            call_last = nurex_fold_either(call_last, &body->body_last);
        }
        /* An (*ACCEPT) can end a call behind any letter of the group. */
        if (tree->features.accepts)
            call_last = nurex_fold_either(call_last, &commit_end);
        call_pass = 2;
        goto again;
    }
    if (call_pass == 2 && nurex_can_recurse(tree)) {
        Newx(dying, tree->count, U32);
        call_pass = 3;
        if (S_nurex_pending_dying_calls(aTHX_ tree, edges, dying))
            goto again;
    }
    Safefree(dying);
    const bool needs_pending = edges[0].needs_pending || (any_letter && has_letters);
    if (needs_pending && !verbs_only)
        S_nurex_pending_mark_apart(aTHX_ tree, edges, &commit_end);
    Safefree(edges);
    return needs_pending;
}

/* Give a class other members. Those in 'remove' can match in some other
 * way, and those in 'add' fold to letters of the class. */
static void
S_nurex_change_class(pTHX_ struct nurex_tree *tree, nurex_node *node,
                     bool depends, SV *remove, SV *add)
{
    resolved_regclass set = tree->classes[NUREX_SET_ID(node)];
    SV *codepoints = invlist_clone(set.codepoints, NULL);
    SAVEFREESV(codepoints);
    SV *utf8_only = set.utf8_only ? invlist_clone(set.utf8_only, NULL) : NULL;
    if (utf8_only)
        SAVEFREESV(utf8_only);

    if (remove && set.waiting) {
        /* Only a class that is a list of alternatives has such members. */
        assert(!set.invert);
        set.taken = remove;
    }
    if (set.invert) {
        assert(!add);
        invlist_union_(codepoints, remove, &codepoints);
    }
    else if (remove) {
        invlist_subtract_(codepoints, remove, &codepoints);
        if (utf8_only)
            invlist_subtract_(utf8_only, remove, &utf8_only);
    }
    else if (depends) {
        /* Under /d a sharp s is "ss" only in a UTF-8 subject. */
        SV *latin1 = NULL;
        invlist_intersection_(add, PL_Latin1, &latin1);
        SAVEFREESV(latin1);
        invlist_subtract_(latin1, codepoints, &latin1);
        invlist_union_(codepoints, add, &codepoints);
        invlist_subtract_(codepoints, latin1, &codepoints);
        if (invlist_len_(latin1)) {
            if (!utf8_only) {
                utf8_only = new_invlist_(2);
                SAVEFREESV(utf8_only);
            }
            invlist_union_(utf8_only, latin1, &utf8_only);
            set.depends = true;
        }
    }
    else
        invlist_union_(codepoints, add, &codepoints);

    if (add && set.waiting) {
        /* These are made of letters written in the class. */
        SV *waiting = NULL;
        invlist_subtract_(add, set.codepoints, &waiting);
        SAVEFREESV(waiting);
        invlist_union_(waiting, set.waiting, &waiting);
        set.waiting = waiting;
    }
    set.codepoints = codepoints;
    set.utf8_only = utf8_only;
    set.letters = set.folded_letters = NULL;
    NUREX_SET_ID(node) = nurex_add_class(tree);
    tree->classes[NUREX_SET_ID(node)] = set;
    node->open_class = false;
    node->fold_classes = false;
}

/* A repeated open class can spell a member such as sharp s as a word.
 * If its letters are already members, the class can read the word in
 * separate iterations. A disjoint following test fixes the end of the
 * greedy run, so its successful split cannot depend on the word arm. */
static bool
S_nurex_fold_word_in_run(pTHX_ struct nurex_tree *tree, nurex_node *group)
{
    if (group->kind != NU_CHOICE || !group->open_class || !group->pending_fold_own
        || group->repeat_max != REG_INFTY || group->repeat_min > 1
        || group->quantifier_mode != NU_GREEDY || !group->next
        || tree->features.calls || tree->features.references)
        return false;
    nurex_node *last = group->last_child;
    nurex_node *atom = last->first_child;
    if (!atom || atom->kind != NU_SET || atom->next || atom->quantified)
        return false;

    const resolved_regclass *set = &tree->classes[NUREX_SET_ID(atom)];
    /* The other arms hold the multi-character members. The last arm
     * must be a fixed set of single characters in either encoding. */
    resolved_regclass single = *set;
    single.multi_matches = NULL;
    if (single.invert || !nurex_fixed_set(&single)
        || (get_regex_charset(NUREX_TEXT(atom).class_flags) == REGEX_DEPENDS_CHARSET
            && !tree->utf8 && !tree->promote_unicode))
        return false;
    nurex_fold_term term = { .set = &single };
    nurex_fold_class_letters(atom, &single, term.letters);
    for (const nurex_node *arm = group->first_child; arm != last; arm = arm->next) {
        const nurex_node *word = arm->first_child;
        if (!word || word->next || word->kind != NU_LITERAL || word->quantified
            || !word->full_fold || nurex_join_op(word->op) != EXACTFU)
            return false;
        const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(word);
        for (U32 j = 0; j < NUREX_LITERAL(word).match_length; j++) {
            if (!isASCII(text[j]) || !nurex_fold_has_letter(&term, text[j]))
                return false;
        }
    }

    SV *members = invlist_clone(single.codepoints, NULL);
    SAVEFREESV(members);
    for (U32 i = nurex_fold_next_gain(term.letters, 1, 0);
         i < C_ARRAY_LENGTH(Multi_char_folds);
         i = nurex_fold_next_gain(term.letters, 1, i + 1))
        members = add_cp_to_invlist(members, Multi_char_folds[i][0]);
    const nurex_edge run = { .kind = NU_EDGE_SET, .codepoints = members };
    const nurex_edge exit = nurex_edge_of(tree, group->next, NU_EDGE_FOLDS, 0);
    if (!nurex_disjoint_edge(&run, &exit) || !nurex_can_merge_retries(tree))
        return false;

    single.codepoints = members;
    single.letters = single.folded_letters = NULL;
    const U32 id = nurex_add_class(tree);
    tree->classes[id] = single;
    group->kind = NU_SET;
    group->literal_form = NU_LITERAL_CLASS;
    NUREX_TEXT(group) = NUREX_TEXT(atom);
    NUREX_SET_ID(group) = id;
    group->first_child = group->last_child = NULL;
    group->open_class = false;
    group->fold_classes = false;
    return true;
}

/* Compile with -DNUREX_OPTIMIZE_CLASS_FOLD_REPEATS=0 to keep the words in
 * every repeat of a class. */
#ifndef NUREX_OPTIMIZE_CLASS_FOLD_REPEATS
#  define NUREX_OPTIMIZE_CLASS_FOLD_REPEATS 1
#endif

/* Under full folding a class with a member such as sharp s is a choice of
 * the word "ss" and a set. This returns the members of a set that a repeat
 * of the class can use without the word, or NULL when there is none.
 *
 * In [s\xDF]+ whatever the word matches in one iteration, the set matches
 * in one for each character. The repeat then has the same ends, and a
 * greedy one first tries each of them in the same order. A lazy one does
 * not, since the word comes before the single characters. A limit counts
 * "ss" as one iteration, so it has to stay with the choice.
 *
 * The word also matches characters that fold to a part of it: "ffi" matches
 * U+FB00 and an i. Those have to be members too. The ones that fold to all
 * of the word are added, as the class loses the word that matched them. */
static SV *
S_nurex_class_without_words(pTHX_ const struct nurex_tree *tree,
                            const nurex_node *group)
{
    /* Only a class as written has these arms. Checking the atoms below
     * rules out captures, code blocks, verbs and calls in the repeat. */
    if (group->kind != NU_CHOICE || !group->written_class || group->open_class
        || group->fold_classes || !group->quantified || group->postponed
        || group->repeat_max != REG_INFTY || group->repeat_min >= REG_INFTY
        || group->quantifier_mode == NU_LAZY
        || group->last_capture != group->capture_floor
        || !group->first_child || group->first_child == group->last_child)
        return NULL;

    const nurex_node *last = group->last_child;
    const nurex_node *atom = last->first_child;
    if (last->kind != NU_SEQUENCE || last->quantified || !atom || atom->next
        || atom->kind != NU_SET || atom->quantified)
        return NULL;
    resolved_regclass single = tree->classes[NUREX_SET_ID(atom)];
    single.multi_matches = NULL;
    const U32 flags = NUREX_TEXT(atom).class_flags;
    if (single.invert || !nurex_fixed_set(&single) || (flags & RXf_PMf_FOLD_FULL)
        || (get_regex_charset(flags) == REGEX_DEPENDS_CHARSET
            && !tree->utf8 && !tree->promote_unicode))
        return NULL;

    SV *members = invlist_clone(single.codepoints, NULL);
    SAVEFREESV(members);
    /* The first pass adds what matches a whole word, and the second looks
     * for the characters that match a part of one. */
    for (unsigned pass = 0; pass < 2; pass++) {
        for (const nurex_node *arm = group->first_child; arm != last; arm = arm->next) {
            const nurex_node *word = arm->first_child;
            if (arm->kind != NU_SEQUENCE || arm->quantified || !word || word->next
                || word->kind != NU_LITERAL || word->quantified
                || !word->full_fold || nurex_join_op(word->op) != EXACTFU)
                return NULL;

            U32 letters[3];
            U32 count = 0;
            const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(word);
            const U8 * const end = p + NUREX_LITERAL(word).match_length;
            while (p < end) {
                const UV cp = tree->utf8 ? utf8_to_uv_or_die(p, end, NULL) : *p;
                p += tree->utf8 ? UTF8SKIP(p) : 1;
                if (count == C_ARRAY_LENGTH(letters))
                    return NULL;
                letters[count] = nurex_fold_letter(cp);
                if (letters[count++] == NUREX_FOLD_NO_LETTER)
                    return NULL;

                /* Every character with this fold, not only the letter */
                U32 from;
                const U32 *rest;
                const Size_t others = inverse_folds_(cp, &from, &rest);
                if (!invlist_contains_cp_(single.codepoints, cp))
                    return NULL;
                for (Size_t i = 0; i < others; i++) {
                    if (!invlist_contains_cp_(single.codepoints, i ? rest[i - 1] : from))
                        return NULL;
                }
            }

            for (U32 i = 0; i < C_ARRAY_LENGTH(Multi_char_folds); i++) {
                const U32 * const fold = Multi_char_folds[i] + 1;
                const U32 length = fold[2] == NUREX_FOLD_NO_LETTER ? 2 : 3;
                for (U32 at = 0; at + length <= count; at++) {
                    if (memNE(fold, letters + at, length * sizeof(*fold)))
                        continue;
                    const UV cp = Multi_char_folds[i][0];
                    if (!pass && length == count)
                        members = add_cp_to_invlist(members, cp);
                    else if (pass && !invlist_contains_cp_(members, cp))
                        return NULL;
                }
            }
        }
    }
    return members;
}

/* A repeat of a set is one instruction, where a choice is a loop that saves
 * its state for each character. The choice can reach an end in more than one
 * way, so something that counts the attempts keeps it. */
static void
S_nurex_class_fold_repeats(pTHX_ struct nurex_tree *tree)
{
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    bool changed = false;
    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *group = tree->nodes[id];
        SV *members = S_nurex_class_without_words(aTHX_ tree, group);
        if (!members)
            continue;
        if (!changed && !nurex_can_merge_retries(tree))
            return;

        const nurex_node *atom = group->last_child->first_child;
        resolved_regclass set = tree->classes[NUREX_SET_ID(atom)];
        set.codepoints = members;
        set.multi_matches = NULL;
        set.letters = set.folded_letters = NULL;
        const nurex_payload text = atom->u;
        const U32 set_id = nurex_add_class(tree);
        tree->classes[set_id] = set;

        /* It is still a class that was written, so no letter beside it can
         * join one of its members. */
        group->kind = NU_SET;
        group->op = END;
        group->literal_form = NU_LITERAL_CLASS;
        group->u = text;
        NUREX_SET_ID(group) = set_id;
        group->first_child = group->last_child = NULL;
        DEBUG_OPTIMISE_MORE_r(re_printf(
            "  parse #%u [%u,%u) repeats a class without its words\n",
            (unsigned)group->origin, (unsigned)group->start,
            (unsigned)group->end));
        changed = true;
        id = group->after - 1;
    }
    if (changed)
        nurex_renumber(tree);
}

/* A fold can cross an edge of a class whose letters are alternatives. The
 * matcher goes on inside a fold only in text, so take those letters out of
 * the class: [s\d] becomes (?:\d|s) and [st\d] becomes (?:\d|(?:s|t)). A
 * character is then matched in one way, by the class or by a letter.
 *
 * A loop over a class that has no such neighbour, as in \b[a-z]+\b, stays
 * a loop over characters. The class gains the characters with a fold that
 * is made of its letters. */
static void
S_nurex_open_pending_classes(pTHX_ struct nurex_tree *tree)
{
    const U32 count = tree->count;
    bool changed = false;
    for (U32 id = 0; id < count; id++) {
        nurex_node *node = tree->nodes[id];
        if (S_nurex_fold_word_in_run(aTHX_ tree, node)) {
            id = node->after - 1;
            changed = true;
            continue;
        }
        if (node->kind != NU_SET || node->pending_fold_apart)
            continue;
        const resolved_regclass *set = &tree->classes[NUREX_SET_ID(node)];
        U32 letters[MULTI_CHAR_FOLD_WORDS] = { 0 };
        S_nurex_pending_class_letters(aTHX_ node, set, letters);
        const bool restricted = node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET;
        const bool depends = !tree->utf8 && !tree->promote_unicode
            && get_regex_charset(NUREX_TEXT(node).class_flags) == REGEX_DEPENDS_CHARSET;

        if (!restricted && node->pending_fold_own && node->repeat_max == REG_INFTY
            && node->repeat_min <= 1 && !set->invert
            && node->quantifier_mode != NU_POSSESSIVE)
        {
            SV *gained = sv_2mortal(new_invlist_(8));
            for (U32 i = nurex_fold_next_gain(letters, 1, 0);
                 i < C_ARRAY_LENGTH(Multi_char_folds);
                 i = nurex_fold_next_gain(letters, 1, i + 1))
                gained = add_cp_to_invlist(gained, Multi_char_folds[i][0]);
            S_nurex_change_class(aTHX_ tree, node, depends, NULL, gained);
            changed = true;
            continue;
        }

        nurex_fold fold = { .tree = tree, .depends = depends };
        nurex_node *words = nurex_fold_new_node(tree, NU_CHOICE, node);
        SV *taken = sv_2mortal(new_invlist_(16));
        for (U32 i = 0; i < MULTI_CHAR_FOLD_LETTERS; i++) {
            if (!NUREX_FOLD_HAS(letters, i))
                continue;
            const UV key = Multi_char_fold_letters[i];
            UV letter = S_nurex_pending_letter(key, restricted);
            nurex_node *arm = nurex_fold_new_node(tree, NU_SEQUENCE, node);
            nurex_append_child(words, arm);
            if (restricted || (!tree->utf8 && letter > U8_MAX)) {
                /* The class supplies this letter. Writing it into the byte
                 * pattern as UTF-8 would change unrelated /d scopes. */
                nurex_node *point = nurex_fold_new_node(tree, NU_CODEPOINT, node);
                point->op = FOLDCHAR;
                NUREX_TEXT(point).codepoint = letter;
                point->fold_charset = node->fold_charset;
                nurex_append_child(arm, point);
            }
            else {
                nurex_fold_term text = {
                    .kind = NU_FOLD_RUN, .text = &letter, .length = 1
                };
                nurex_fold_build_text(&fold, &text, arm);
                arm->first_child->full_fold = true;
            }

            U32 from;
            const U32 *rest;
            const Size_t others = inverse_folds_(key, &from, &rest);
            taken = add_cp_to_invlist(taken, letter);
            for (Size_t j = 0; j < others; j++) {
                const UV cp = j ? rest[j - 1] : from;
                if (!restricted || S_nurex_aa_folds_to(aTHX_ cp, letter))
                    taken = add_cp_to_invlist(taken, cp);
            }
        }
        if (!words->first_child)
            continue;

        nurex_node *whole = nurex_fold_new_node(tree, NU_SET, node);
        whole->literal_form = NU_LITERAL_CLASS;
        NUREX_TEXT(whole) = NUREX_TEXT(node);
        S_nurex_change_class(aTHX_ tree, whole, depends, taken, NULL);

        node->kind = NU_CHOICE;
        node->op = 0;
        node->literal_form = 0;
        node->pending_fold_bracket = false;
        set = &tree->classes[NUREX_SET_ID(whole)];
        const bool has_others = set->invert || set->posixl || set->flags
            || set->runtime_defns || invlist_len_(set->codepoints)
            || (set->utf8_only && invlist_len_(set->utf8_only));
        if (has_others) {
            nurex_node *arm = nurex_fold_new_node(tree, NU_SEQUENCE, node);
            nurex_append_child(node, arm);
            nurex_append_child(arm, whole);
            if (words->first_child != words->last_child) {
                arm = nurex_fold_new_node(tree, NU_SEQUENCE, node);
                nurex_append_child(node, arm);
                nurex_append_child(arm, words);
            }
            else
                nurex_append_child(node, words->first_child);
        }
        else {
            for (nurex_node *arm = words->first_child; arm; ) {
                nurex_node *next = arm->next;
                nurex_append_child(node, arm);
                arm = next;
            }
        }
        tree->features.alternatives = true;
        if (node->quantified)
            tree->features.group_repeat = true;
        changed = true;
    }
    if (changed) {
#ifdef DEBUGGING
        tree->respelled = true;
#endif
        nurex_renumber(tree);
    }
}

/* Which verbs make a difference in a short pattern if they are passed inside
 * a fold that nothing can finish. The attempt fails there in any case, so a
 * (*PRUNE) or a (*THEN) matters only if it can take away another way to try
 * from the same start. A lookbehind has one, as it can try several places to
 * begin. A (*COMMIT) also gives up the starts after it. */
static enum nurex_fold_search
S_nurex_short_fold_search(const RExC_state_t *pRExC_state)
{
    const struct nurex_tree *tree = pRExC_state->nurex;
    if (!(RExC_seen & REG_VERBARG_SEEN))
        return NU_FOLD_NAMES;
    if ((RExC_seen & REG_LOOKBEHIND_SEEN)
        || (RExC_rx->intflags & PREGf_DYNAMIC_EVAL))
        return NU_FOLD_THENS;

    if (!tree->features.alternatives) {
        /* Behind one of these there is only one start. */
        const nurex_node *first = tree->count > 2 ? tree->nodes[2] : NULL;
        return first && first->kind == NU_ANCHOR
               && (first->op == SBOL || first->op == GPOS)
               ? NU_FOLD_NAMES : NU_FOLD_COMMITS;
    }

    /* A (*THEN) in the only alternation goes on with the next alternative, as
     * the failure does. Outside of one it is a (*PRUNE). */
    bool alternation = false;
    U32 end = 0;
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        if ((node->kind == NU_CHOICE || node->kind == NU_RESET)
            && node->first_child != node->last_child)
        {
            if (alternation)
                return NU_FOLD_THENS;
            alternation = true;
            end = node->after;
        }
        else if (node->kind == NU_VERB && NUREX_VERB(node) == NU_THEN && id >= end)
            return NU_FOLD_THENS;
    }
    return NU_FOLD_PRUNES;
}

/* Under /d the full folds are available when the subject is UTF-8. */
static bool
S_nurex_needs_pending_fold(pTHX_ const RExC_state_t *pRExC_state)
{
    struct nurex_tree *tree = pRExC_state->nurex;
#ifdef DEBUGGING
    if (tree->output)
        return false;
#endif
    const bool classes = tree->features.fold_classes;
    if (!RExC_i_is_simple)
        return false;

    if (!tree->features.explicit_folds || (!tree->features.folds && !classes))
        return false;

    /* A subpattern call can reach the same literal twice. In a short
     * pattern without such a path, a verb can still be reached after the
     * first part of a fold. */
    const bool verbs_only = !classes && tree->features.literals < 2
                          && !tree->features.calls && !tree->features.quantifiers
                          && !tree->features.commits;
    const enum nurex_fold_search verbs = verbs_only
                          ? S_nurex_short_fold_search(pRExC_state) : NU_FOLD_ALL;
    if (verbs == NU_FOLD_NAMES && !tree->features.named_verbs)
        return false;

    if (classes)
        S_nurex_project_fold_classes(aTHX_ tree);
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        switch (node->kind) {
            case NU_LITERAL:
                switch (nurex_join_op(S_nurex_pending_literal_op(node))) {
                    case EXACT:
                    case EXACT_NF:
                    case EXACTL:
                    case EXACTFS:
                    case EXACTFL:
                        /* No fold crosses the edge of one of these, but it
                         * can cross other edges in the pattern. */
                        break;
                    case EXACTFAA:
                        break;
                    case EXACTF:
                    case EXACTFU:
                        /* The parser ends a literal before it is longer. A
                         * class without /i, such as [Bb], can be one too. It
                         * has no letter of a fold to several characters. */
                        assert(NUREX_LITERAL(node).match_length <= U8_MAX);
                        break;
                    default:
                        assert(0);
                        return false;
                }
                break;
            case NU_CHOICE:
            case NU_SEQUENCE:
            case NU_CAPTURE:
            case NU_ATOMIC:
            case NU_ANCHOR:
            case NU_BOUNDARY:
            case NU_SET:
            case NU_POSIX:
                break;
            case NU_VERB:
                /* The position that a (*MARK) or a (*SKIP) without a name
                 * keeps is between two characters, as the edge of a
                 * lookahead is. */
                break;
            case NU_CLASS:
                assert(node->op == REG_ANY || node->op == SANY);
                break;
            case NU_CODEPOINT:
                /* A character that a byte pattern can't have as text, from
                 * outside /i or under /l. No fold goes through it. */
                assert(node->op == ANYOF || node->op == ANYOFL);
                break;
            case NU_ASSERTION:
            case NU_RESET:
            case NU_CONDITIONAL:
            case NU_CALL:
            case NU_BACKREF:
            case NU_SCRIPT_RUN:
            case NU_EVAL:
            case NU_LINEBREAK:
            case NU_WIDE_SEQUENCE:
            case NU_GRAPHEME:
                break;
            default:
                assert(0);  /* The rewrites make the others, later */
                return false;
        }
    }
    if (verbs_only && !S_nurex_find_pending_folds(aTHX_ tree, verbs))
        return false;
    if (!S_nurex_find_pending_folds(aTHX_ tree, NU_FOLD_ALL))
        return false;
    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        if (node->kind == NU_LITERAL)
            node->op = S_nurex_pending_literal_op(node);
    }
    if (classes) {
        S_nurex_open_pending_classes(aTHX_ tree);
        if (!S_nurex_find_pending_folds(aTHX_ tree, NU_FOLD_ALL))
            return false;
    }
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        if (node->kind == NU_LITERAL
            && (node->op == EXACTFU || node->op == EXACTFUP))
            tree->pending_fold_bytes = true;
        if ((node->kind == NU_LITERAL && nurex_join_op(node->op) == EXACTFAA)
            || (node->kind == NU_CODEPOINT && node->op == FOLDCHAR
                && node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET)
            || (node->kind == NU_WIDE_SEQUENCE
                && (NUREX_WIDE_SEQUENCE(node).flags & FOLDEQ_UTF8_NOMIX_ASCII)))
        {
            tree->pending_fold_aa = true;
            tree->pending_fold_bytes = true;
        }
    }
    return true;
}

/* The parser leaves a (*fold_break) for an empty lookaround, since it does
 * not know what will be around it. Keep those that a fold would cross. The
 * tree without the others is that of the pattern without the lookarounds. */
static void
S_nurex_settle_breaks(pTHX_ const RExC_state_t *pRExC_state)
{
    struct nurex_tree *tree = pRExC_state->nurex;
    const bool classes = tree->features.fold_classes;
    if (tree->features.explicit_folds && (tree->features.folds || classes)) {
        assert(RExC_i_is_simple);
        if (classes)
            S_nurex_project_fold_classes(aTHX_ tree);
        /* This is called for what it does to the breaks. */
        PERL_UNUSED_RESULT(
            S_nurex_find_pending_folds(aTHX_ tree, NU_FOLD_ALL));
    }

    bool changed = false;
    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        if (node->droppable) {
            nurex_detach(node);
            changed = true;
            id = node->after - 1;
        }
        else if (node->kind == NU_BOUNDARY && NUREX_BOUNDARY(node) == NU_FOLD_BREAK)
            tree->features.fold_breaks = true;
    }
    if (!changed)
        return;
#ifdef DEBUGGING
    tree->index_current = false;
#endif
    nurex_index_tree(tree);
#ifdef DEBUGGING
    tree->index_current = true;
#endif
}

/* Expose literal text before planning changes to the tree. Removing
 * a redundant quantifier or replacing a known backreference can allow
 * a join, and the joined words can then take text from a common suffix.
 * Finish the structural rewrites before analysis reads the node index. */
void
Perl_nurex_rewrite(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_REWRITE;

    struct nurex_tree *tree = pRExC_state->nurex;
    /* The parts are found among letters, so before those are changed. */
    const bool want_dead = NUREX_OPTIMIZE_DEAD && tree->features.commits
                        && !(RExC_seen & NU_SEEN_VERB_OR_CODE);
#ifdef DEBUGGING
    assert(tree->retries_counted || !(RExC_seen & REG_PESSIMIZE_SEEN));
    tree->source_sets = tree->parsed_sets = tree->set_count;
    nurex_check_index(tree, (U32)RExC_npar - 1);
#endif
    tree->search.has_code = cBOOL(pRExC_state->code_blocks
                                  || (RExC_rx->intflags & PREGf_DYNAMIC_EVAL));
    if (tree->features.droppable) {
        S_nurex_settle_breaks(aTHX_ pRExC_state);
        NUREX_AST(tree, "Drop breaks of empty lookarounds");
    }
    tree->pending_fold = S_nurex_needs_pending_fold(aTHX_ pRExC_state);
    if (NUREX_PENDING_FOLD(tree)) {
        nurex_mark_nonfolding(tree);
        nurex_show_rewrite(tree);
        if (want_dead)
            nurex_drop_dead(pRExC_state, false);
        /* The matcher doesn't carry a fold from one of these to another */
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            if (node->kind == NU_LITERAL && nurex_join_op(node->op) == EXACTFL)
            {
                nurex_join_literals(tree, 0, 0, UTF);
                break;
            }
        }
        NUREX_AST(tree, "Find where a fold can cross a node edge");
        return;
    }
    /* Text alone is joined below. */
    bool want_folds = NUREX_FOLD_ACROSS
        && (tree->features.fold_classes
            || (tree->features.folds && (tree->features.quantifiers
                                         || tree->features.alternatives)));
#ifdef DEBUGGING
    bool dropped_zero = false;
    if (tree->output && tree->features.fold_classes) {
        nurex_show_rewrite(tree);
        return;
    }
    /* Removing an assertion, combining alternatives or joining repeats
     * can erase the property that promoted /d to Unicode rules. Under
     * use bytes we can't upgrade the result to compensate, since that
     * would expose UTF-8 octets on interpolation. Print the parsed tree
     * while it still has the property. */
    if (tree->output && tree->promote_unicode && IN_BYTES) {
        nurex_show_rewrite(tree);
        return;
    }
    /* With an arm gone, the source would lose a flag change written in
     * it, and letters could become ones that a fold can join. */
    if (tree->output && want_dead
        && (tree->features.folds || tree->features.flag_changes)
        && nurex_drop_dead(pRExC_state, true))
    {
        nurex_show_rewrite(tree);
        return;
    }
    /* The rules for folds make classes and text that the source does not
     * have. Whoever compiles the output applies them again. */
    if (tree->output && want_folds) {
        const bool rewritten = nurex_join_folds(pRExC_state, true);
        /* A letter whose loop gained characters has its text still. */
        tree->source_sets = tree->set_count;
        if (rewritten) {
            nurex_show_rewrite(tree);
            return;
        }
        want_folds = false;
    }
    if (tree->output && tree->features.folds) {
        for (U32 i = 0; i < tree->count && !tree->output_letters; i++)
            tree->output_letters = nurex_output_letter(tree, tree->nodes[i], true);
    }
#endif
    if (tree->features.fold_classes) {
        S_nurex_project_fold_classes(aTHX_ tree);
        NUREX_AST(tree, "Project fold classes");
    }
    if (tree->features.folds) {
        nurex_mark_nonfolding(tree);
        NUREX_AST(tree, "Identify nonfolding literals");
    }

#ifdef DEBUGGING
    /* Emission can skip a zero repeat without joining its neighbours.
     * Recompiling the printed pattern can join them, as in /f[xy]{0}f/i,
     * or lose flags that affect marks, \G or lookbehind diagnostics. */
    const bool drop_zero = tree->output && tree->spelling && !tree->features.folds
                           && !(RExC_seen & (REG_VERBARG_SEEN | REG_GPOS_SEEN
                                            | REG_LOOKBEHIND_SEEN));
#endif
    /* x{1} is x. Forget the quantifier before anything asks whether a
     * node is quantified, so its text joins its neighbours. A
     * possessive one still makes its operand atomic, and a group in
     * clear capture mode still clears its captures on entry. */
    if (tree->features.quantifiers) {
        for (U32 i = 0; i < tree->count; i++) {
            nurex_node *node = tree->nodes[i];
#ifdef DEBUGGING
            if (drop_zero && NUREX_DISCARD_ZERO_REPEAT(node)) {
                memset(tree->spelling + node->start, NU_REMOVED,
                       node->end - node->start);
                nurex_detach(node);
                dropped_zero = true;
                i = node->after - 1;
                continue;
            }
#endif
            if (node->quantified && node->repeat_min == 1
                && node->repeat_max == 1 && !node->postponed
                && node->quantifier_mode != NU_POSSESSIVE
                && !(node->clear_captures
                     && node->last_capture > node->capture_floor))
            {
                node->quantified = false;
                node->once = true;
                NUREX_AST_EDIT(tree, (aTHX_ tree, "drop {1} from #%u", (unsigned)node->origin));
            }
        }
        NUREX_AST(tree, "Simplify quantifiers");
    }
#ifdef DEBUGGING
    if (dropped_zero) {
        tree->index_current = false;
        nurex_index_tree(tree);
        tree->index_current = true;
        nurex_check_index(tree, (U32)RExC_npar - 1);
    }
#endif
    /* A backreference in lookbehind must still get the usual width
     * diagnostic, even if its value happens to be known. */
    if (NUREX_OPTIMIZE_CONSTANT_BACKREFS && tree->features.references
        && tree->features.quantifiers && !(RExC_seen & REG_LOOKBEHIND_SEEN)) {
        nurex_constant_backrefs(pRExC_state);
        NUREX_AST(tree, "Resolve constant backreferences");
    }
    if (want_dead && !(NUREX_IS_OUTPUT(tree) && (tree->features.folds
                                                 || tree->features.flag_changes))
        && nurex_drop_dead(pRExC_state, false) && !NUREX_IS_OUTPUT(tree))
    {
        DECLARE_AND_GET_RE_DEBUG_FLAGS;
        DEBUG_OPTIMISE_r(nurex_deparse(tree, NU_PREVIEW));
    }
    NUREX_AST(tree, "Drop alternatives that cannot match");
    /* Before alternatives become a class. The rules are for letters, and
     * not for a class that the pattern has. */
    if (want_folds && nurex_join_folds(pRExC_state, false)) {
        DECLARE_AND_GET_RE_DEBUG_FLAGS;
        DEBUG_OPTIMISE_r(nurex_deparse(tree, NU_PREVIEW));
    }
    NUREX_AST(tree, "Join multi-character folds");
    if (NUREX_OPTIMIZE_CLASS_FOLD_REPEATS && tree->features.group_repeat
        && tree->features.folds && !RExC_i_is_simple && !IN_BYTES
        && !NUREX_IS_OUTPUT(tree))
    {
        S_nurex_class_fold_repeats(aTHX_ tree);
        NUREX_AST(tree, "Repeat classes without their words");
    }
    /* In the output of re::optimize a dropped arm would take a flag change
     * with it. Letters or a \G beside a group with one arm left are not read
     * as they are beside a choice, when the output is compiled again. */
    if (NUREX_OPTIMIZE_DUPLICATES && tree->features.alternatives
        && !tree->retries_counted && !nurex_reports_in_match(pRExC_state)
        && !(NUREX_IS_OUTPUT(tree)
             && (tree->features.folds || tree->features.flag_changes
                 || (RExC_seen & REG_VERBARG_SEEN)))
        && nurex_drop_duplicates(tree))
    {
        DECLARE_AND_GET_RE_DEBUG_FLAGS;
        DEBUG_OPTIMISE_r(nurex_deparse(tree, NU_PREVIEW));
    }
    NUREX_AST(tree, "Drop duplicate alternatives");
    if (tree->features.class_copies && !NUREX_IS_OUTPUT(tree)) {
        nurex_drop_class_copies(tree);
        NUREX_AST(tree, "Drop repeated members of classes");
    }
    if (NUREX_OPTIMIZE_CLASS_CHOICES && tree->features.alternatives) {
        nurex_class_choices(tree);
        NUREX_AST(tree, "Combine alternatives into classes");
    }
    if (tree->features.literals > 1) {
        nurex_join_literals(tree, 0, 0, UTF);
        NUREX_AST(tree, "Join adjacent literals");
    }
    /* A synthetic alternation must not become the target of (*THEN). */
    if (tree->features.fold_classes && !(RExC_seen & REG_CUTGROUP_SEEN)) {
        S_nurex_plan_fold_class_runs(aTHX_ tree);
        NUREX_AST(tree, "Plan fold class runs");
    }
    /* The text from re::optimize has to keep it, as that is compiled again. */
    if (tree->features.fold_breaks && !NUREX_IS_OUTPUT(tree)) {
        nurex_drop_breaks(tree);
        NUREX_AST(tree, "Drop fold breaks");
    }
    if (NUREX_OPTIMIZE_DISTRIBUTE && tree->used && tree->features.alternatives) {
        nurex_distribute_words(tree);
        NUREX_AST(tree, "Distribute literal text into alternatives");
    }
    /* After joining, which relies on neighbouring literals being
     * neighbours in the literal pool as well. */
    if (NUREX_OPTIMIZE_ASSERTIONS && tree->features.assertions
        && !(RExC_seen & NU_SEEN_VERB_OR_CODE)) {
        nurex_drop_assertions(tree);
        NUREX_AST(tree, "Drop redundant assertions");
    }
    nurex_rewrite_tree(pRExC_state);
#ifdef DEBUGGING
    /* An empty string in m/$pattern/ would reuse the last successful
     * pattern. Spell out the empty match when the rewrite exposed it. */
    if (dropped_zero && !SvCUR(tree->output))
        sv_setpvs(tree->output, "(?:)");
#endif
}
