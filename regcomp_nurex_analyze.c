/*
 *     Everything about us, everything around us, everything we know
 *     and can know of is composed ultimately of patterns of nothing;
 *     that's the bottom line, the final truth. So where we find we
 *     have any control over those patterns, why not make the most
 *     elegant ones, the most enjoyable and good ones, in our own terms?
 *
 *     [Iain M. Banks, _Consider Phlebas_, Fal 'Ngeestra]
 */

/* Plan the program for the tree that survived rewriting.
 *
 * Perl_nurex_analyze() uses the final preorder indices to connect
 * three decisions. How much text can each subtree consume? Which
 * repeated bodies and alternatives have a specialized instruction?
 * What can the executor check before it tries the program?
 *
 * The width memo holds the per-node bounds. Search reads it before
 * lookbehind can reuse it, and it dies at LEAVE. The overall bounds
 * in tree->width survive, as do the repeat and alternative plans in
 * tree->analysis and tree->choices and the checks in tree->search. */

#ifdef PERL_EXT_RE_BUILD
#  include "re_top.h"
#endif

#include "EXTERN.h"
#define PERL_IN_REGEX_ENGINE
#define PERL_IN_REGCOMP_ANY
#define PERL_IN_REGCOMP_NUREX_ANALYZE_C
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

/* Multiply a width in characters by a repeat count. Zero copies of
 * an unbounded body and any number of copies of an empty body both
 * have width zero. Saturate before the product can overflow. */
static SSize_t
S_nurex_repeat_width(SSize_t width, U32 count)
{
    PERL_ARGS_ASSERT_NUREX_REPEAT_WIDTH;

    /* Nearly every node is matched once. Keep the division, which
     * costs as much as the rest of measuring a node, for real repeats. */
    if (count == 1)
        return width;
    if (!count || !width)
        return 0;
    if (count == REG_INFTY || width > OPTIMIZE_INFTY / count)
        return OPTIMIZE_INFTY;
    return width * count;
}

/* body measures one iteration in characters. The enclosing sequence
 * applies the quantifier, whereas a call enters the group just once.
 * Keep early success separate. In a(*ACCEPT)b the trailing b adds to
 * the ordinary width but cannot raise the minimum for that exit. */
struct nurex_width_entry {
    nurex_width body;
    SSize_t accept_min;
    U32 parent, next;
    bool started, done;
};

/* Bound the number of subject characters that can match this text.
 * Under /iu, for example, "ss" can take one character or two. Work
 * backwards over the folded text so that each possible contraction
 * can use the shortest match already found for the remaining suffix. */
static nurex_width
S_encoded_literal_width(pTHX_ const U8 *literal, STRLEN length, U8 op, bool utf8)
{
    const U8 *literal_end = literal + length;
    const U8 *text = literal;
    const U8 *end = literal_end;
    const bool restricted = op == EXACTFAA || op == EXACTFAA_NO_TRIE;
    if (op == EXACTFS || !isEXACTFish(op)) {
        const SSize_t len = utf8 ? (SSize_t)utf8_length(text, end) : end - text;
        const nurex_width width = { len, len };
        return width;
    }

    /* Some byte and locale opcodes leave part of the folding to the matcher. */
    const STRLEN size = length * UTF8_MAXBYTES_CASE + 1;
    U8 short_folded[U8_MAX * UTF8_MAXBYTES_CASE + 1];
    U8 *folded = short_folded;
    if (size > sizeof(short_folded))
        Newx(folded, size, U8);
    const bool refold = op == EXACTF || op == EXACTFL
                     || op == EXACTFUP || op == EXACTFAA_NO_TRIE;
    bool has_locale_dotted_i = false;
    if (refold || !utf8) {
        U8 *out = folded;
        folded[0] = '\0';
        const U32 flags = FOLD_FLAGS_FULL
                        | (restricted ? FOLD_FLAGS_NOMIX_ASCII : 0);
        for (const U8 *p = text; p < end; ) {
            if (refold) {
                STRLEN len = 1;
                const UV value = utf8 ? valid_utf8_to_uv(p, &len) : *p;
                p += len;
                has_locale_dotted_i |= op == EXACTFL
                    && value == LATIN_CAPITAL_LETTER_I_WITH_DOT_ABOVE;
                to_uni_fold_flags_(value, out, &len, flags);
                out += len;
            }
            else {
                append_utf8_from_native_byte(*p++, &out);
            }
        }
        text = folded;
        end = out;
    }

    /* Check both lengths where two- and three-character folds overlap. */
    U32 short_min_chars[U8_MAX * UTF8_MAXBYTES_CASE + 1];
    U32 *min_chars = short_min_chars;
    if ((STRLEN)(end - text) >= C_ARRAY_LENGTH(short_min_chars))
        Newx(min_chars, end - text + 1, U32);
    min_chars[end - text] = 0;
    for (const U8 *p = end; p > text; ) {
        p--;
        if (UTF8_IS_CONTINUATION(*p))
            continue;
        const U8 *next = p + UTF8SKIP(p);
        U32 shortest = min_chars[next - text] + 1;
        bool may_contract = !restricted || !isASCII(*p);
        for (U8 count = 2; may_contract && count <= UTF8_MAX_FOLD_CHAR_EXPAND
                          && next < end; count++)
        {
            may_contract = !restricted || !isASCII(*next);
            next += UTF8SKIP(next);
            if (may_contract
                && (is_MULTI_CHAR_FOLD_utf8_safe(p, next) == (STRLEN)(next - p)
                    || (restricted && memEQs((const char *)p, next - p,
                                    LATIN_SMALL_LETTER_LONG_S_UTF8
                                    LATIN_SMALL_LETTER_LONG_S_UTF8))))
                shortest = MIN(shortest, min_chars[next - text] + 1);
        }
        min_chars[p - text] = shortest;
    }
    nurex_width width = { min_chars[0], (SSize_t)utf8_length(text, end) };
    if (has_locale_dotted_i) {
        const SSize_t turkic_min =
            S_minimum_turkic_folded_chars(aTHX_ literal, literal_end, folded);
        width.min = MIN(width.min, turkic_min);
    }
    if (min_chars != short_min_chars)
        Safefree(min_chars);
    if (folded != short_folded)
        Safefree(folded);
    return width;
}

static nurex_width
S_nurex_literal_width(pTHX_ const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_LITERAL_WIDTH;

    return S_encoded_literal_width(aTHX_
        (const U8 *)tree->literals + NUREX_OFFSET(node),
        NUREX_LITERAL(node).match_length, node->op, tree->utf8);
}

/* A computed sequence keeps its original UTF-8 spelling. Measure it
 * like a literal that the executor will fold at match time. */
void
Perl_wide_sequence_width(pTHX_ SV *word, U8 mode, SSize_t *min, SSize_t *max)
{
    PERL_ARGS_ASSERT_WIDE_SEQUENCE_WIDTH;

    const U8 op = (mode & WIDESEQ_EXACT) ? EXACT
                : (mode & FOLDEQ_SIMPLE) ? EXACTFS
                : (mode & FOLDEQ_LOCALE) ? EXACTFL
                : (mode & FOLDEQ_UTF8_NOMIX_ASCII) ? EXACTFAA_NO_TRIE
                : EXACTFUP;
    const nurex_width width = S_encoded_literal_width(aTHX_
                            (const U8 *)SvPVX(word), SvCUR(word), op, true);
    *min = width.min;
    *max = width.max;
}

/* Convert one iteration's width to its contribution to the enclosing
 * sequence. An assertion can inspect a wide span without consuming it. */
static nurex_width
S_nurex_quantified_width(const nurex_node *node, nurex_width body,
                         bool lookbehind)
{
    PERL_ARGS_ASSERT_NUREX_QUANTIFIED_WIDTH;

    if (node->kind == NU_ASSERTION
        || (!lookbehind && node->repeat_max < node->repeat_min))
    {
        const nurex_width empty = { 0, 0 };
        return empty;
    }
    body.min = nurex_repeat_width(body.min, node->repeat_min);
    body.max = nurex_repeat_width(body.max, node->repeat_max);
    return body;
}

/* Whether the letters of a node each take a whole character of a byte string,
 * because no longer fold is there under its rules. A folded class with a named
 * or a negated set counts as a third under any rules. */
static bool
S_nurex_has_byte_folds(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_HAS_BYTE_FOLDS;

    if (node->kind == NU_LITERAL && node->op == EXACTF)
        return true;
    /* A class with one letter such as "a" is a literal that has the same
     * opcode under /d and /u. Its flags still tell which it was. */
    if (node->kind == NU_LITERAL
        ? node->literal_form != NU_LITERAL_CLASS || !isEXACTFish(node->op)
        : node->kind != NU_SET)
        return false;
    return !node->fold_third && (NUREX_TEXT(node).class_flags & RXf_PMf_FOLD)
        && get_regex_charset(NUREX_TEXT(node).class_flags) == REGEX_DEPENDS_CHARSET;
}

/* Start a fresh memo entry. A leaf can usually supply its own width.
 * For a composite node or a reference, 'next' tells the width walk
 * which child or capture body it needs first. */
static void
S_nurex_start_width(pTHX_ const struct nurex_tree *tree, U32 id,
                    nurex_width_entry *entry)
{
    PERL_ARGS_ASSERT_NUREX_START_WIDTH;

    const nurex_node *node = tree->nodes[id];
    entry->started = TRUE;
    entry->accept_min = OPTIMIZE_INFTY;
    switch (node->kind) {
        case NU_LITERAL:
            entry->body = nurex_literal_width(tree, node);
            break;
        case NU_CLASS:
        case NU_SET:
        case NU_POSIX:
        case NU_CODEPOINT:
            entry->body.min = entry->body.max = 1;
            break;
        case NU_WIDE_SEQUENCE:
            wide_sequence_width(NUREX_WIDE_SEQUENCE(node).text,
                                NUREX_WIDE_SEQUENCE(node).flags,
                                &entry->body.min, &entry->body.max);
            break;
        case NU_FOLD_CLASS_RUN:
            entry->body.min = NUREX_FOLD_CLASS_RUN(node).min;
            entry->body.max = NUREX_FOLD_CLASS_RUN(node).count;
            break;
        case NU_LINEBREAK:
            entry->body.min = 1;
            entry->body.max = 2;
            break;
        case NU_GRAPHEME:
            entry->body.min = 1;
            entry->body.max = OPTIMIZE_INFTY;
            break;
        case NU_EVAL:
            if (NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL)
                entry->body.max = OPTIMIZE_INFTY;
            break;
        case NU_ANCHOR:
        case NU_BOUNDARY:
            break;
        case NU_VERB:
            if (NUREX_VERB(node) == NU_ACCEPT)
                entry->accept_min = 0;
            break;
        case NU_CALL:
            if (NUREX_REF(node).target) {
                /* A call uses the capture body even if the definition is
                 * quantified or occurs later. On a cycle the maximum is
                 * unbounded. S_nurex_widths may refine the minimum. */
                entry->next = tree->captures[NUREX_REF(node).target].node;
                break;
            }
            /* Whole-pattern recursion has no separate capture body. */
            if (tree->call_min)
                entry->body.min = tree->call_min[0];
            entry->body.max = OPTIMIZE_INFTY;
            break;
        case NU_BACKREF:
            /* The reference is at least as long as the shortest text
             * its group can capture. Leave the maximum open: nothing
             * downstream has met a backreference of fixed width. */
            if (nurex_plain_backref(tree, node))
                entry->next = tree->captures[NUREX_REF(node).target].node;
            entry->body.max = OPTIMIZE_INFTY;
            break;
        case NU_SEQUENCE:
            if (id + 1 < node->after)
                entry->next = id + 1;
            break;
        case NU_ASSERTION:
        case NU_ATOMIC:
        case NU_SCRIPT_RUN:
        case NU_CHOICE:
        case NU_CAPTURE:
        case NU_RESET:
            entry->next = id + 1;
            entry->body.min = OPTIMIZE_INFTY;
            break;
        case NU_CONDITIONAL:
            if (NUREX_REF(node).predicate != NU_DEFINE) {
                const U32 first = nurex_conditional_first_arm(tree->nodes, id);
                entry->next = first;
                if (tree->nodes[first]->after < node->after)
                    entry->body.min = OPTIMIZE_INFTY;
            }
            break;
        default:
            NOT_REACHED;
    }
}

/* Measure each dependency once per round. Each unfinished entry
 * doubles as a stack frame. 'next' names the result we need before
 * resuming this node. 'parent' tells us who is waiting for us, which
 * can be a forward call far from our parent in the syntax tree.
 * An entry already started but not done lies on the active path.
 * Waiting for it again would close a cycle. */
static void
S_nurex_measure_width(pTHX_ struct nurex_tree *tree, nurex_width_entry *memo,
                      U32 root, bool lookbehind)
{
    PERL_ARGS_ASSERT_NUREX_MEASURE_WIDTH;

    if (memo[root].done)
        return;

    /* For the warning about a variable length, the pending-fold walk
     * compares the lengths in characters. */
    const bool in_thirds = lookbehind
                         && (!NUREX_PENDING_FOLD(tree) || tree->lookbehind_starts);
    /* An accept_min that is not known counts as zero, also in a pattern
     * without an ACCEPT. Outside a lookbehind, do not go by it then. */
    const bool catches = lookbehind || tree->features.accepts;
    U32 id = root;
    for (;;) {
        nurex_width_entry *entry = &memo[id];
        const nurex_node *node = tree->nodes[id];
        if (!entry->started) {
            nurex_start_width(tree, id, entry);
            const bool byte_folds = tree->byte_starts && nurex_has_byte_folds(node);
            if (byte_folds && node->kind == NU_LITERAL)
                entry->body.min = entry->body.max = NUREX_LITERAL(node).match_length;
            /* Keep the minimum in thirds until the whole lookbehind is
             * measured. */
            if (in_thirds && !entry->next) {
                entry->body.min = node->fold_third && tree->lookbehind_starts ? 1
                                : nurex_repeat_width(entry->body.min, 3);
                if (tree->lookbehind_starts && tree->features.explicit_folds && !byte_folds)
                    entry->body.min = nurex_fold_thirds(tree, node, entry->body.min);
            }
        }

        if (!entry->next) {
            /* The test for a single letter has no members left */
            if (node->kind == NU_CHOICE && node->fold_third && tree->lookbehind_starts)
                entry->body.min = MIN(entry->body.min, 1);
            else if (node->empty_test && tree->lookbehind_starts)
                entry->body.min = MIN(entry->body.min, 3);
            /* An atomic body catches an ACCEPT. That can make the body
             * shorter, but it does not end anything around it. */
            if (catches && (node->kind == NU_ATOMIC
                            || (node->kind == NU_SCRIPT_RUN && NUREX_ATOMIC_RUN(node))))
            {
                entry->body.min = MIN(entry->body.min, entry->accept_min);
                entry->accept_min = OPTIMIZE_INFTY;
            }
            entry->done = TRUE;
            if (id == root)
                return;
            id = entry->parent;
            continue;
        }

        const U32 child = entry->next;
        const nurex_node *operand = tree->nodes[child];
        nurex_width_entry *dep = &memo[child];
        nurex_width width = { 0, 0 };
        if (operand->kind != NU_ASSERTION) {
            if (!dep->started) {
                dep->parent = id;
                id = child;
                continue;
            }
            if (dep->done)
                width = dep->body;
            else {
                /* A call back into a group still being measured. */
                width.max = OPTIMIZE_INFTY;
                if (tree->call_min)
                    width.min = nurex_repeat_width(tree->call_min[child],
                                                   in_thirds ? 3 : 1);
            }
        }

        if (node->kind == NU_BACKREF) {
            /* One iteration of the group set the value. */
            if (dep->done)
                entry->body.min = MIN(width.min, dep->accept_min);
            entry->next = 0;
            continue;
        }
        if (node->kind == NU_CALL) {
            /* The call enters at OPEN, inside the definition's repeat. */
            entry->body = width;
            if (dep->done) {
                entry->body.min = MIN(width.min, dep->accept_min);
#ifdef DEBUGGING
                if (!lookbehind)
                    tree->width_calls++;
#endif
            }
            /* A fold can go on through the call, so a part of a character
             * at either end of the group need not be a whole one. */
            if (tree->lookbehind_starts && entry->body.min != OPTIMIZE_INFTY)
                entry->body.min -= entry->body.min % 3;
            entry->next = 0;
            continue;
        }

        /* A possessive repeat catches an ACCEPT too. That ends the repeat,
         * and not only the iteration that it is in. */
        const bool possessive = catches
                             && operand->quantifier_mode == NU_POSSESSIVE;
        if (!possessive && operand->kind != NU_ASSERTION && dep->done
            && operand->repeat_max
            && (lookbehind || operand->repeat_min <= operand->repeat_max))
        {
            SSize_t accepted = dep->accept_min;
            if (node->kind == NU_SEQUENCE)
                accepted += MIN(entry->body.min, OPTIMIZE_INFTY - accepted);
            entry->accept_min = MIN(entry->accept_min, accepted);
        }
        else if (operand->kind != NU_ASSERTION && !dep->done && !tree->call_min) {
            /* A forward reference led here from inside this operand, so it
             * is not known yet whether an ACCEPT in it ends the match. */
            entry->accept_min = 0;
        }

        width = nurex_quantified_width(operand, width, lookbehind);
        if (possessive && dep->done && operand->repeat_max)
            width.min = MIN(width.min, dep->accept_min);
        if (node->kind == NU_SEQUENCE) {
            entry->body.min += MIN(width.min, OPTIMIZE_INFTY - entry->body.min);
            entry->body.max += MIN(width.max, OPTIMIZE_INFTY - entry->body.max);
        }
        else {
            entry->body.min = MIN(entry->body.min, width.min);
            entry->body.max = MAX(entry->body.max, width.max);
        }
        entry->next = operand->after < node->after ? operand->after : 0;
    }
}

#include "regcomp_nurex_search.inc"

/* Tighten the lower bound through recursive calls. With
 * -DNUREX_OPTIMIZE_CALL_WIDTH=0 a cycle contributes a minimum of zero. */
#ifndef NUREX_OPTIMIZE_CALL_WIDTH
#  define NUREX_OPTIMIZE_CALL_WIDTH 1
#endif
#define NUREX_CALL_WIDTH_ROUNDS 16

/* True if the first thing a group does is run a code block. Making such
 * a group optional gets a warning that other empty groups do not. */
static bool
S_nurex_begins_with_code(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_BEGINS_WITH_CODE;

    while ((node->kind == NU_CHOICE || node->kind == NU_RESET
            || node->kind == NU_SEQUENCE)
           && node->first_child
           && (node->kind == NU_SEQUENCE
               || node->first_child == node->last_child))
    {
        node = node->first_child;
        if (node->quantified)
            return false;
    }
    return node->kind == NU_EVAL && NUREX_EVAL(node).mode != NU_DYNAMIC_EVAL;
}

/* Whether to warn that a quantifier is on something that matches no text. */
static bool
S_nurex_repeats_nothing(pTHX_ struct nurex_tree *tree, nurex_width_entry *memo,
                        U32 id)
{
    PERL_ARGS_ASSERT_NUREX_REPEATS_NOTHING;

    const nurex_node *node = tree->nodes[id];
    if (!node->quantified || NUREX_IS_VERB_OR_FOLD_BREAK(node)
        || node->repeat_max < node->repeat_min
        || node->capture_floor != node->last_capture)
        return false;

    if (node->kind == NU_CALL && NUREX_REF(node).target) {
        /* A call enters inside the definition's quantifier. Its
         * capture is implicit, but inner captures are observable. */
        const U32 target = tree->captures[NUREX_REF(node).target].node;
        const nurex_node *group = tree->nodes[target];
        if (group->last_capture != group->capture_floor + 1
            || node->repeat_max > REG_INFTY / 3
            || (!node->repeat_min && node->repeat_max == 1))
            return false;
        nurex_measure_width(tree, memo, target, FALSE);
        return memo[target].body.max == 0;
    }

    if (node->postponed
        || (!node->repeat_min && node->repeat_max
            && !nurex_begins_with_code(node)))
        return false;
    if (node->kind == NU_ASSERTION)
        return true;
    nurex_measure_width(tree, memo, id, FALSE);
    return memo[id].body.max == 0;
}

/* Give the warnings that depend on how much text a part of the pattern can
 * match. They are about the pattern as it was written, so call this before
 * the rewrite. With the arm gone that cannot match, (?:(?=a)b|)+ would
 * repeat nothing. */
void
Perl_nurex_warn_widths(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_WARN_WIDTHS;

    struct nurex_tree *tree = pRExC_state->nurex;
    const bool repeats = tree->features.quantifiers && ckWARN(WARN_REGEXP)
                      && TO_OUTPUT_WARNINGS(RExC_precomp_end)
                      && !pRExC_state->lint_message; /* An error already */
    const bool lookbehinds = (RExC_seen & REG_LOOKBEHIND_SEEN)
                          && RExC_npar > 1
                          && ckWARN_d(WARN_EXPERIMENTAL__VLB);
    if (!repeats && !lookbehinds)
        return;

    ENTER;
    nurex_width_entry *memo;
    Newxz(memo, tree->count, nurex_width_entry);
    SAVEFREEPV(memo);
    for (U32 id = 0; repeats && id < tree->count; id++) {
        if (nurex_repeats_nothing(tree, memo, id)) {
            WARN_HELPER_(RExC_precomp_end, packWARN(WARN_REGEXP),
                ck_warner(packWARN(WARN_REGEXP),
                          "Quantifier unexpected on zero-length expression "
                          "in regex m/%" UTF8f "/",
                          UTF8fARG(UTF, RExC_precomp_end - RExC_precomp,
                                   RExC_precomp)));
            break;
        }
    }

    if (lookbehinds) {
        /* The rules for widths are different in a lookbehind. */
        Zero(memo, tree->count, nurex_width_entry);
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            if (!nurex_is_lookbehind(node))
                continue;
            nurex_measure_width(tree, memo, id, TRUE);
            const nurex_width body = memo[id].body;
            if (body.max > U8_MAX)
                break;      /* An error, given with the final widths */
            if (node->capture_floor < node->last_capture
                && MIN(body.min, memo[id].accept_min) != nurex_repeat_width(body.max,
                                            NUREX_PENDING_FOLD(tree) ? 1 : 3))
            {
                ckWARNexperimental_with_arg(RExC_parse, WARN_EXPERIMENTAL__VLB,
                    "Variable length %s lookbehind with capturing is experimental",
                    NUREX_ASSERTION(node) == NU_POSITIVE_LOOKBEHIND ? "positive" : "negative");
            }
        }
    }
    LEAVE;
}

/* Fill the memo for search and repeat planning and return the bounds
 * for the whole pattern. */
static nurex_width
S_nurex_widths(pTHX_ RExC_state_t *pRExC_state, nurex_width_entry *memo)
{
    PERL_ARGS_ASSERT_NUREX_WIDTHS;

    struct nurex_tree *tree = pRExC_state->nurex;

    /* A group that calls itself is as short as its shortest path that
     * returns. Start every called group at "never returns" and measure
     * again until no group gets shorter. Each round settles the groups
     * whose shortest path needs one more level of calls, so a pattern
     * needs about as many rounds as its calls nest. An estimate is too
     * long until the rounds stop, so nothing reads one before then.
     * ACCEPT ends a call early. A pattern with verbs keeps the older
     * bound, in which a call into a group being measured is empty. */
    SSize_t *call_min = NULL;
    tree->call_min = NULL;
    if (NUREX_OPTIMIZE_CALL_WIDTH
        && (RExC_seen & REG_RECURSE_SEEN) && !(RExC_seen & REG_VERBARG_SEEN))
    {
        Newx(call_min, tree->count, SSize_t);
        SAVEFREEPV(call_min);
        /* Only a group or the whole pattern can be called. Any other
         * node met again on the way down is measured as empty. */
        for (U32 i = 0; i < tree->count; i++)
            call_min[i] = !i || tree->nodes[i]->kind == NU_CAPTURE
                        ? OPTIMIZE_INFTY : 0;
        tree->call_min = call_min;
    }
    unsigned rounds = 0;
    bool settled = FALSE;
    for (;;) {
#ifdef DEBUGGING
        tree->width_calls = 0;
#endif
        /* Definitions and assertion bodies have their own quantified
         * atoms, even though their text contributes no inline width.
         * Starting from the top, a call that closes a cycle always
         * lands on a group, which has an estimate. */
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            nurex_measure_width(tree, memo, id, FALSE);
            tree->analysis[id].empty_body = node->kind == NU_ASSERTION
                                         || memo[id].body.max == 0;
        }
        if (!tree->call_min || settled)
            break;

        bool shorter = FALSE;
        for (U32 id = 0; id < tree->count; id++) {
            if (id && tree->nodes[id]->kind != NU_CAPTURE)
                continue;
            if (memo[id].body.min < call_min[id]) {
                call_min[id] = memo[id].body.min;
                shorter = TRUE;
            }
        }
        settled = TRUE;
        if (shorter && ++rounds < NUREX_CALL_WIDTH_ROUNDS)
            settled = FALSE;
        else if (shorter) {
            /* Too many levels to settle cheaply. Use the older bound. */
            tree->call_min = NULL;
        }
        else {
            /* A group that never returns cannot match. Give it the
             * older bound, so that no minimum is left unbounded. */
            bool unbounded = FALSE;
            for (U32 id = 0; id < tree->count; id++) {
                if (call_min[id] == OPTIMIZE_INFTY
                    && (!id || tree->nodes[id]->kind == NU_CAPTURE))
                {
                    call_min[id] = 0;
                    unbounded = TRUE;
                }
            }
            if (!unbounded)
                break;
        }
        Zero(memo, tree->count, nurex_width_entry);
    }
    tree->call_min = NULL;
    nurex_width width = nurex_quantified_width(tree->nodes[0], memo[0].body,
                                               FALSE);
    width.min = MIN(width.min, memo[0].accept_min);
    return width;
}

/* CURLYM forgets the paths through each successful iteration. This is safe
 * when all paths consume the same number of characters and only the repeat
 * itself can publish capture state. A retry can pass \G at the same width
 * and make a match that began before pos() succeed. */
static bool
S_nurex_plain_repeat_body(const struct nurex_tree *tree, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_PLAIN_REPEAT_BODY;

    U32 assertion_end = 0;
    for (U32 child = id + 1; child < tree->nodes[id]->after; child++) {
        const nurex_node *node = tree->nodes[child];
        /* Lookarounds finish their own backtracking before the enclosing
         * iteration resumes. Outside them a variable count can leave
         * paths to retry, even when the enclosing width is fixed. */
        if (child >= assertion_end && node->quantified
            && node->repeat_min != node->repeat_max)
            return false;
        switch (node->kind) {
            case NU_ANCHOR:
                if (node->op == KEEPS || node->op == GPOS)
                    return false;
                break;
            case NU_ASSERTION:
                assertion_end = MAX(assertion_end, node->after);
                break;
            case NU_CALL:   /* Simple targets checked by the planner. */
            case NU_BOUNDARY:
            case NU_ATOMIC:
            case NU_CHOICE:
            case NU_RESET:
            case NU_SEQUENCE:
            case NU_CLASS:
            case NU_POSIX:
            case NU_CODEPOINT:
                break;
            case NU_LITERAL:
                if (node->op == EXACTFL || node->op == EXACTFLU8)
                    return false;
                break;
            case NU_SET:
                if (tree->classes[NUREX_SET_ID(node)].runtime_defns
                    || tree->classes[NUREX_SET_ID(node)].flags)
                    return false;
                break;
            default:
                return false;
        }
    }
    return true;
}

/* A fixed positive width lets the matcher back up by one iteration
 * without retracing its path. Record where CURLYN or CURLYM can do
 * that and still reproduce the captures. Leave other groups to the
 * emitter's usual choice of loop. */
static void
S_nurex_plan_repeats(pTHX_ RExC_state_t *pRExC_state,
                     const nurex_width_entry *widths)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_REPEATS;

    if ((RExC_seen & NU_SEEN_VERB_OR_CODE) || RExC_contains_locale)
        return;

    struct nurex_tree *tree = pRExC_state->nurex;
    /* A call normally enters at OPEN. CURLYN has its own call entry
     * that tests one character regardless of the repeat bounds. In
     * either case the call restores its capture on return and a single
     * literal or character test leaves no choice to revisit. */
    if (RExC_seen & REG_RECURSE_SEEN) {
        for (U32 i = 0; i < tree->count; i++) {
            const nurex_node *call = tree->nodes[i];
            if (call->kind != NU_CALL)
                continue;
            const U32 number = NUREX_REF(call).target;
            if (!number)
                return;
            const U32 id = tree->captures[number].node;
            const nurex_node *group = tree->nodes[id];
            if (group->after != id + 3
                || widths[id].body.min != widths[id].body.max)
                return;
            const nurex_node *atom = tree->nodes[id + 2];
            if (atom->quantified || (atom->kind != NU_LITERAL
                                     && atom->kind != NU_POSIX
                                     && atom->kind != NU_CLASS))
                return;
            if (group->quantified && (!RE_OPTIMIZE_CURLYX_TO_CURLYN
                                      || widths[id].body.min != 1
                                      || !nurex_simple_repeat(tree, atom)))
                return;
        }
    }
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    for (U32 id = 1; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        /* A mode group around one capture can use the same fixed-width
         * loop as a repeat on the capture itself. Keep the wrapper in
         * the tree for the printer and never remove a call entry. */
        U32 body = id;
        if (node->kind == NU_CHOICE && node->quantified
            && !(RExC_seen & REG_RECURSE_SEEN)
            && node->after > id + 3 && tree->nodes[id + 1]->after == node->after
            && tree->nodes[id + 2]->kind == NU_CAPTURE
            && !tree->nodes[id + 2]->quantified
            && tree->nodes[id + 2]->after == node->after
            && tree->nodes[id + 3]->after == node->after)
            body = id + 2;
        const bool capture = tree->nodes[body]->kind == NU_CAPTURE;
        const nurex_width width = widths[id].body;
        if ((!capture && node->kind != NU_CHOICE && node->kind != NU_RESET)
            || !node->quantified || !node->repeat_max
            || node->repeat_max < node->repeat_min
            || (node->repeat_min == 1 && node->repeat_max == 1)
            || width.min <= 0 || width.min != width.max || width.max == OPTIMIZE_INFTY
            || node->last_capture != node->capture_floor + capture
            || nurex_needs_long_link(tree->nodes, id)
            || !nurex_plain_repeat_body(tree, body))
            continue;

        nurex_node_analysis *analysis = &tree->analysis[id];
        if (RE_OPTIMIZE_CURLYX_TO_CURLYN && capture && width.min == 1
            && node->after == body + 3 && !tree->nodes[body + 2]->quantified
            && nurex_simple_repeat(tree, tree->nodes[body + 2]))
            analysis->repeat_op = CURLYN;
        else if (RE_OPTIMIZE_CURLYX_TO_CURLYM)
            analysis->repeat_op = CURLYM;
        if (analysis->repeat_op) {
            /* A loop without a capture must leave paren zero alone.
             * CURLYM can close the last capture when it tries the tail
             * if no backreference, condition, call or code block can
             * observe it between iterations. */
            if (capture) {
                if (node->clear_captures)
                    analysis->repeat_flags |= CURLYNM_CLEAR_CAPTURE_MODE;
                if (analysis->repeat_op == CURLYM && !tree->features.references
                    && !(pRExC_state->code_blocks && pRExC_state->code_blocks->count))
                    analysis->repeat_flags |= CURLYM_CLOSE_AT_B;
            }
            DEBUG_OPTIMISE_r(re_printf("nurex repeat #%u at byte %u -> %s%s\n",
                              (unsigned)id, (unsigned)node->start,
                              REGNODE_NAME(analysis->repeat_op),
                              (analysis->repeat_flags & CURLYM_CLOSE_AT_B)
                                  ? " (close capture at tail)" : ""));
        }
    }
}

/* The least length of a lookbehind in whole characters, from one in thirds */
static U16
S_nurex_least_start(const nurex_width_entry *entry)
{
    PERL_ARGS_ASSERT_NUREX_LEAST_START;

    SSize_t least = MIN(entry->body.min, entry->accept_min);
    least = least / 3 + cBOOL(least % 3);
    return least > entry->body.max ? U16_MAX : (U16)MIN(least, U16_MAX - 1);
}

/* Find the least length of each lookbehind in a pattern with /ii, or with a
 * (?[ ]) that has an empty test, in whole characters. It decides which starts
 * are tried, and a verb or a recursion can show that, so it has to be that of
 * the pattern as written. This runs before the rewrites, which can join
 * letters or make a class out of alternatives. U16_MAX stands for one that
 * has no start at all.
 *
 * Under /d the lengths can depend on the subject. If the pattern is not UTF-8,
 * the ones for a byte string are found as well. */
void
Perl_nurex_measure_starts(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_MEASURE_STARTS;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (!(RExC_seen & REG_LOOKBEHIND_SEEN) || !NUREX_MEASURES_STARTS(tree))
        return;

    ENTER;
    nurex_width_entry *memo;
    Newxz(memo, tree->count, nurex_width_entry);
    SAVEFREEPV(memo);
    tree->lookbehind_starts = true;
    bool byte_folds = false;
    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        byte_folds |= nurex_has_byte_folds(node);
        if (!nurex_is_lookbehind(node))
            continue;
        nurex_measure_width(tree, memo, id, TRUE);
        NUREX_LEAST(node) = nurex_least_start(&memo[id]);
    }
    if (byte_folds && !tree->utf8 && !tree->promote_unicode) {
        nurex_width_entry *byte_memo;
        Newxz(byte_memo, tree->count, nurex_width_entry);
        SAVEFREEPV(byte_memo);
        tree->byte_starts = true;
        for (U32 id = 0; id < tree->count; id++) {
            nurex_node *node = tree->nodes[id];
            if (!nurex_is_lookbehind(node))
                continue;
            nurex_measure_width(tree, byte_memo, id, TRUE);
            const U16 least = nurex_least_start(&byte_memo[id]);
            const SSize_t most = byte_memo[id].body.max;
            assert(least >= NUREX_LEAST(node) && most <= memo[id].body.max);
            if (least != NUREX_LEAST(node) || most != memo[id].body.max) {
                NUREX_BYTE_LEAST(node) = least;
                NUREX_BYTE_MOST(node) = (U16)MIN(most, U16_MAX - 1);
            }
        }
        tree->byte_starts = false;
    }
    tree->lookbehind_starts = false;
    LEAVE;
}

/* It is less than any distance, so MAX() of two ways prefers a real one. */
#define NUREX_NO_WAY (-OPTIMIZE_INFTY - 1)

static const nurex_reach nurex_reach_empty = {
    .start = NUREX_NO_WAY, .end = NUREX_NO_WAY
};
static const nurex_reach nurex_reach_fails = {
    .text = NUREX_NO_WAY, .start = NUREX_NO_WAY, .end = NUREX_NO_WAY
};
static const nurex_reach nurex_reach_unknown = {
    .text = OPTIMIZE_INFTY, .start = OPTIMIZE_INFTY, .end = OPTIMIZE_INFTY
};

/* Put text in front of a way that ends 'distance' characters on */
PERL_STATIC_INLINE SSize_t
S_nurex_reach_after(SSize_t text, SSize_t distance)
{
    if (text == NUREX_NO_WAY || distance == NUREX_NO_WAY)
        return NUREX_NO_WAY;
    if (text == OPTIMIZE_INFTY || distance == OPTIMIZE_INFTY
        || (distance > 0 && text > OPTIMIZE_INFTY - distance))
        return OPTIMIZE_INFTY;
    return text + distance;
}

/* 'part' and then 'rest'. The rest can be left out if there is an (*ACCEPT)
 * in the part, and the way then goes on behind both. */
static nurex_reach
S_nurex_gpos_sequence(nurex_reach part, nurex_reach rest)
{
    PERL_ARGS_ASSERT_NUREX_GPOS_SEQUENCE;

    nurex_reach both;
    const SSize_t least = part.accepts ? 0 : rest.least;

    both.least = part.least + MIN(least, OPTIMIZE_INFTY - part.least);
    both.text = S_nurex_reach_after(part.text, rest.text);
    if (part.accepts)
        both.text = MAX(both.text, part.text);
    both.start = MAX(part.start, S_nurex_reach_after(part.text, rest.start));

    /* The end moves on by at least the text of the rest. */
    both.end = part.end;
    if (part.end != NUREX_NO_WAY && part.end != OPTIMIZE_INFTY)
        both.end = part.end < 0 && least > OPTIMIZE_INFTY + part.end
                 ? -OPTIMIZE_INFTY : part.end - least;
    both.end = MAX(both.end, rest.end);
    both.accepts = part.accepts || rest.accepts;
    return both;
}

/* The iterations before the one with the first \G pass none. */
static nurex_reach
S_nurex_gpos_repeat(nurex_reach part, U32 min, U32 max)
{
    PERL_ARGS_ASSERT_NUREX_GPOS_REPEAT;

    if (max < min) {
        nurex_reach fails = nurex_reach_fails;
        fails.accepts = part.accepts && max;
        return fails;
    }

    nurex_reach all = part;
    const SSize_t text = part.text == NUREX_NO_WAY ? 0 : part.text;
    all.least = part.accepts && min ? part.least
                                    : nurex_repeat_width(part.least, min);
    if (part.text != NUREX_NO_WAY || !min)
        all.text = nurex_repeat_width(text, max);
    if (max)
        all.start = S_nurex_reach_after(
            nurex_repeat_width(text, max == REG_INFTY ? max : max - 1),
            part.start);
    else {
        all.start = NUREX_NO_WAY;
        all.accepts = false;
    }
    return all;
}

/* Whether a node without children takes the whole of each character that it
 * matches. Under full folding a letter can be a part of a fold, and so can a
 * class with a written member, and any test in (*fold_classes:...). */
static bool
S_nurex_takes_whole(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_TAKES_WHOLE;

    switch (node->kind) {
        case NU_WIDE_SEQUENCE:      /* It has the rules of its operand */
            return cBOOL(NUREX_WIDE_SEQUENCE(node).flags & ~FOLDEQ_UTF8_NOMIX_ASCII);
        case NU_LINEBREAK:
        case NU_GRAPHEME:
            return true;
        case NU_CLASS:
        case NU_POSIX:
            return !node->fold_classes;
        case NU_SET:
            return !node->fold_part;
        default:
            return node->literal_form == NU_LITERAL_CLASS ? !node->fold_part
                                                          : !node->full_fold;
    }
}

/* What is known of a node before its children and the calls are. */
static nurex_reach
S_nurex_gpos_start(pTHX_ const struct nurex_tree *tree, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_GPOS_START;

    const nurex_node *node = tree->nodes[id];
    nurex_reach reach = nurex_reach_empty;
    switch (node->kind) {
        case NU_SEQUENCE:
        case NU_BOUNDARY:
        case NU_CALL:
            break;
        case NU_ANCHOR:
            if (node->op == GPOS) {
                reach.text = NUREX_NO_WAY;
                reach.start = reach.end = 0;
            }
            break;
        case NU_VERB:
            if (NUREX_VERB(node) == NU_FAIL)
                reach = nurex_reach_fails;
            reach.accepts = NUREX_VERB(node) == NU_ACCEPT;
            break;
        case NU_EVAL:
            if (NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL)
                reach.text = OPTIMIZE_INFTY;
            break;
        case NU_BACKREF:
            reach.text = OPTIMIZE_INFTY;
            break;
        case NU_CONDITIONAL:
            /* One without a "no" can match nothing. */
            if (tree->nodes[nurex_conditional_first_arm(tree->nodes, id)]->after
                == node->after)
                break;
            /* FALLTHROUGH */
        case NU_CHOICE:
        case NU_CAPTURE:
        case NU_RESET:
        case NU_ATOMIC:
        case NU_SCRIPT_RUN:
        case NU_ASSERTION:
            /* No alternative so far */
            reach.least = OPTIMIZE_INFTY;
            reach.text = NUREX_NO_WAY;
            break;
        default: {
            nurex_width_entry width;
            Zero(&width, 1, nurex_width_entry);
            nurex_start_width(tree, id, &width);
            reach.least = nurex_takes_whole(node) ? width.body.min : 0;
            reach.text = tree->byte_starts && node->kind == NU_LITERAL
                                           && nurex_has_byte_folds(node)
                       ? NUREX_LITERAL(node).match_length : width.body.max;
            break;
        }
    }
    return reach;
}

/* Work out every node from what is known of the calls, or from nothing if
 * 'called' is NULL. 'owners' has the node that takes the parts of each node:
 * itself, or the sequence around a group that only groups. Children come after their parents and are added to them
 * from the last to the first. Store what a call to each group reaches in
 * 'bodies' and return it for the whole pattern. */
static nurex_reach
S_nurex_gpos_round(const struct nurex_tree *tree, const U32 *owners,
                   const nurex_reach *first, const nurex_reach *called,
                   nurex_reach *parts, nurex_reach *bodies)
{
    PERL_ARGS_ASSERT_NUREX_GPOS_ROUND;

    Copy(first, parts, tree->count, nurex_reach);
    for (U32 id = tree->count; id-- > 0; ) {
        const nurex_node *node = tree->nodes[id];
        const nurex_node *parent = id ? tree->nodes[node->parent] : NULL;
        const bool condition = parent && parent->kind == NU_CONDITIONAL
            && id < nurex_conditional_first_arm(tree->nodes, node->parent);
        nurex_reach *part = &parts[id];

        if (owners[id] != id)       /* Its parts are in the one around it */
            continue;

        switch (node->kind) {
            case NU_CALL:
                *part = called ? called[NUREX_REF(node).target]
                               : nurex_reach_unknown;
                part->accepts = false;
                break;
            case NU_ATOMIC:
                part->accepts = false;
                break;
            case NU_SCRIPT_RUN:
                if (NUREX_ATOMIC_RUN(node))
                    part->accepts = false;
                break;
            case NU_CONDITIONAL:
                if (NUREX_REF(node).predicate == NU_DEFINE)
                    *part = nurex_reach_empty;
                break;
            case NU_ASSERTION: {
                /* A negative one that holds passes no \G. As a condition it
                 * can fail to hold, and "no" can follow a \G in it. */
                const bool negative =
                       NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKAHEAD
                    || NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKBEHIND;
                const SSize_t distance = negative && !condition ? NUREX_NO_WAY
                    : nurex_is_lookbehind(node) ? part->end : part->start;
                *part = nurex_reach_empty;
                part->start = part->end = distance;
                break;
            }
            default:
                break;
        }

        /* A call enters a group inside its repeat. */
        if (!id)
            bodies[0] = *part;
        else if (node->kind == NU_CAPTURE)
            bodies[NUREX_CAPTURE_ID(node)] = *part;
        if (node->quantified) {
            *part = nurex_gpos_repeat(*part, node->repeat_min, node->repeat_max);
            if (node->quantifier_mode == NU_POSSESSIVE)
                part->accepts = false;
        }
        if (!id)
            break;

        nurex_reach *whole = &parts[owners[node->parent]];
        if (parent->kind == NU_SEQUENCE || condition)
            *whole = nurex_gpos_sequence(*part, *whole);
        else {
            whole->least = MIN(whole->least, part->least);
            whole->text = MAX(whole->text, part->text);
            whole->start = MAX(whole->start, part->start);
            whole->end = MAX(whole->end, part->end);
            whole->accepts |= part->accepts;
        }
    }
    return parts[0];
}

/* The distance to the first \G for the whole pattern, from what 'first' has for
 * each node. The other arrays are for use in here.
 *
 * What a call reaches is that of its group. To begin with no group has a way
 * through it. Each round then gets those right that are one call deeper. What
 * still grows after a round for each group is in a recursion and has no limit.
 * One more round for each group carries that on to the others. If something
 * does not fit even then, take nothing as known of any call. */
static SSize_t
S_nurex_gpos_farthest(const struct nurex_tree *tree, const U32 *owners,
                      const nurex_reach *first, U32 groups, nurex_reach *parts,
                      nurex_reach *called, nurex_reach *bodies)
{
    PERL_ARGS_ASSERT_NUREX_GPOS_FARTHEST;

    for (U32 i = 0; i < groups; i++)
        called[i] = bodies[i] = nurex_reach_fails;

    nurex_reach whole;
    for (U32 round = 0; ; round++) {
        whole = nurex_gpos_round(tree, owners, first, called, parts,
                                 bodies);
        if (!tree->features.calls)
            break;

        bool changed = false, grew = false, fell = false;
        for (U32 i = 0; i < groups; i++) {
            const nurex_reach *before = &called[i], *now = &bodies[i];
            fell |= now->least < before->least;
            grew |= now->text > before->text || now->start > before->start
                 || now->end > before->end;
            changed |= now->least != before->least || now->text != before->text
                    || now->start != before->start || now->end != before->end;
        }
        if (!changed)
            break;
        if (round < groups) {
            Copy(bodies, called, groups, nurex_reach);
            continue;
        }
        if (grew && round - groups < groups) {
            for (U32 i = 0; i < groups; i++) {
#define WIDEN(field)                                                    \
    if (bodies[i].field > called[i].field) called[i].field = OPTIMIZE_INFTY
                WIDEN(text);
                WIDEN(start);
                WIDEN(end);
#undef WIDEN
            }
            continue;
        }
        if (grew || fell)
            whole = nurex_gpos_round(tree, owners, first, NULL, parts,
                                     bodies);
        break;
    }
    return MAX(whole.start, 0);
}

/* Find the most characters that a match can take before it passes a \G. That
 * is how far m//g has to back up from pos(). A code block can run at every
 * start from there on, and it can die, so do not back up farther. Every \G
 * on a way holds at the same place, so only the first one counts, and the
 * text before it is text on a way that passes none: in (?:a\G)*b\G it is
 * the "a" or the "b" and not both. In (?:(*ACCEPT)\G)c\G there is none, as a
 * way that leaves out the first \G has no "c" either. So the parts of a group
 * that only groups are parts of the sequence that it is in.
 *
 * This comes from the pattern as written.
 * It runs before the rewrites, which can move or drop parts.
 *
 * Under /d the lengths can depend on the subject, as they do for the starts of
 * a lookbehind. If the pattern is not UTF-8, find the distance in a byte
 * string as well. */
void
Perl_nurex_measure_gpos(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_MEASURE_GPOS;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (!NUREX_FARTHEST_GPOS || !(RExC_seen & REG_GPOS_SEEN))
        return;
    /* This was looked at only if there is a verb, a call or the like. */
    if (((RExC_seen & REG_VERBARG_SEEN) || tree->features.references)
        && !RExC_text_before_gpos)
        return;

    ENTER;
    const U32 groups = RExC_npar;       /* with the whole pattern as 0 */
    U32 *owners;
    nurex_reach *first, *parts, *called, *bodies;
    Newx(owners, tree->count, U32);
    SAVEFREEPV(owners);
    Newx(first, tree->count, nurex_reach);
    SAVEFREEPV(first);
    Newx(parts, tree->count, nurex_reach);
    SAVEFREEPV(parts);
    Newx(called, groups, nurex_reach);
    SAVEFREEPV(called);
    Newx(bodies, groups, nurex_reach);
    SAVEFREEPV(bodies);
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        first[id] = nurex_gpos_start(tree, id);
        owners[id] = id;
        if (!id || node->quantified)
            continue;

        /* A group that only groups is a choice with one sequence in it. */
        const nurex_node *parent = tree->nodes[node->parent];
        if (node->kind == NU_CHOICE
            ? parent->kind == NU_SEQUENCE
              && tree->nodes[id + 1]->after == node->after
            : node->kind == NU_SEQUENCE && parent->kind == NU_CHOICE
              && owners[node->parent] != node->parent)
            owners[id] = owners[node->parent];
    }
    tree->gpos_distance = nurex_gpos_farthest(tree, owners, first, groups,
                                              parts, called, bodies);
    tree->gpos_byte_distance = tree->gpos_distance;

    if (!tree->utf8 && !tree->promote_unicode) {
        bool shorter = false;
        tree->byte_starts = true;
        for (U32 id = 0; id < tree->count; id++) {
            if (!nurex_has_byte_folds(tree->nodes[id]))
                continue;
            const nurex_reach reach = nurex_gpos_start(tree, id);
            shorter |= reach.text != first[id].text;
            first[id] = reach;
        }
        tree->byte_starts = false;
        if (shorter) {
            tree->gpos_byte_distance = nurex_gpos_farthest(tree, owners, first,
                                              groups, parts, called, bodies);
            assert(tree->gpos_byte_distance <= tree->gpos_distance);
        }
    }
    LEAVE;
}

/* Save the range of starting distances for each lookbehind. This
 * reuses the ordinary width table under different rules, so it must
 * run after the last reader of the ordinary widths, including the
 * plan dump. */
static void
S_nurex_lookbehind_widths(pTHX_ RExC_state_t *pRExC_state, nurex_width_entry *memo)
{
    PERL_ARGS_ASSERT_NUREX_LOOKBEHIND_WIDTHS;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (RExC_seen & REG_LOOKBEHIND_SEEN) {
        bool measuring_lookbehind = false;
        tree->lookbehind_starts = !NUREX_MEASURES_STARTS(tree);
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            if (!nurex_is_lookbehind(node))
                continue;
            if (!measuring_lookbehind) {
                /* In a lookbehind the minimum can be in thirds, so it can't
                 * share the memo of the walk for the search.
                 * A boundary alone does not require this analysis. */
                Zero(memo, tree->count, nurex_width_entry);
                measuring_lookbehind = true;
            }
            nurex_measure_width(tree, memo, id, TRUE);
            nurex_width body = memo[id].body;
            if (NUREX_MEASURES_STARTS(tree))
                body.min = NUREX_LEAST(node) == U16_MAX
                         ? OPTIMIZE_INFTY : MIN(NUREX_LEAST(node), body.max);
            else {
                body.min = MIN(body.min, memo[id].accept_min);
                body.min = body.min / 3 + cBOOL(body.min % 3);
            }
            if (body.min > body.max) {
                /* No start is in range. Keep the body for calls to captures
                 * inside it, but fail before its first verb can run. */
                tree->analysis[id].lookbehind_min = 1;
                tree->analysis[id].lookbehind_max = 0;
                continue;
            }

            /* This limit is tested on the rewritten pattern, which can be
             * shorter than the text. A rewrite must never make the
             * compiler refuse a pattern that it accepts as written.
             * Accepting more is fine. */
            if (body.max > U8_MAX)
                FAIL2("Lookbehind longer than %" UVuf " not implemented", (UV)U8_MAX);
            assert(body.min <= body.max);
            tree->analysis[id].lookbehind_min = (U8)body.min;
            tree->analysis[id].lookbehind_max = (U8)body.max;
        }
    }
}

#ifdef DEBUGGING
/* Use the same notation for widths and offsets. Print an exact value
 * once and spell out an open upper bound as "inf". */
static void
S_nurex_dump_range(pTHX_ nurex_width range)
{
    PERL_ARGS_ASSERT_NUREX_DUMP_RANGE;

    if (range.max == OPTIMIZE_INFTY)
        re_printf("%zd..inf", range.min);
    else if (range.min == range.max)
        re_printf("%zd", range.min);
    else
        re_printf("%zd..%zd", range.min, range.max);
}

/* Show the choices the emitter will use while the per-node widths
 * that explain them are still available. Node numbers refer to the
 * tree after rewriting. */
static void
S_nurex_dump_plan(pTHX_ const struct nurex_tree *tree,
                  const nurex_width_entry *widths)
{
    PERL_ARGS_ASSERT_NUREX_DUMP_PLAN;

    static const char * const methods[] = {
        "branches", "masked class", "word trie", "jump trie", "single word"
    };
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    re_printf("\nnurex plan width=");
    nurex_dump_range(tree->width);
    re_printf(" characters\n");
    for (U32 i = 0; i < tree->count; i++) {
        const U32 choice = tree->analysis[i].alternatives;
        if (choice) {
            const nurex_choice_plan *plan = &tree->choices[choice];
            re_printf("  #%-5u %u arms -> %s", (unsigned)i,
                      (unsigned)plan->group.count, methods[plan->method]);
            if (plan->method == NU_WORD_TRIE || plan->method == NU_JUMP_TRIE
                || plan->method == NU_SINGLE_WORD)
                re_printf(" %s", REGNODE_NAME(plan->literal_type));
            else if (!plan->group.all_prefixed)
                re_printf(" (missing literal prefix)");
            else if (plan->group.nested && !plan->group.words_only)
                re_printf(" (nested continuations with a verb)");
            else if (!plan->literal_type)
                re_printf(" (incompatible literal rules)");
            if (plan->group.nested && plan->method != NU_BRANCHES)
                re_printf(" (combined nested arms)");
            if (plan->group.has_empty && (plan->method == NU_WORD_TRIE
                                          || plan->method == NU_JUMP_TRIE))
                re_printf(" (accepts empty word)");
            re_printf("\n");
            if (plan->method == NU_JUMP_TRIE) {
                SV *text = sv_newmortal();
                for (U32 j = nurex_leaf_arm(tree->nodes, plan->group.first,
                                            plan->group.after);
                     j < plan->group.after;
                     j = nurex_next_arm(tree->nodes, j, plan->group.after,
                                        plan->group.nested)) {
                    const nurex_arm arm = nurex_arm_prefix(tree->nodes, j);
                    if (!arm.prefix) {
                        re_printf("         \"\" -> end of arm\n");
                        continue;
                    }
                    const nurex_node *prefix = tree->nodes[arm.prefix];
                    re_printf("         %s -> ",
                        pv_pretty(text, tree->literals + NUREX_OFFSET(prefix),
                                  NUREX_LITERAL(prefix).match_length, 64, NULL, NULL,
                                  PERL_PV_PRETTY_QUOTE | PERL_PV_PRETTY_ELLIPSES
                                  | PERL_PV_ESCAPE_NONASCII
                                  | (tree->utf8 ? PERL_PV_ESCAPE_UNI : 0)));
                    if (arm.continuation < tree->nodes[j]->after)
                        re_printf("continue at #%u\n", (unsigned)arm.continuation);
                    else
                        re_printf("end of arm\n");
                }
            }
        }
    }
    if (tree->search.prefix_end && tree->search.prefix_end < tree->count)
        re_printf("  restrict search checks to the prefix before %s #%u\n",
                  tree->nodes[tree->search.prefix_end]->kind == NU_CALL
                      ? "call"
                  : tree->nodes[tree->search.prefix_end]->kind == NU_SET
                      ? "undefined property" : "verb",
                  (unsigned)tree->search.prefix_end);
    if (tree->search.check_all)
        re_printf("  fixed literal covers the whole match\n");
    if (tree->search.anchors & PREGf_SKIP)
        re_printf("  try only the first character of each class run\n");
    if (tree->search.anchors & PREGf_IMPLICIT)
        re_printf("  leading dot-star implies an anchor\n");
    if (tree->search.anchors & PREGf_ANCH_GPOS)
        re_printf("  \\G fixes start at pos() - %zu characters\n", tree->search.gofs);
    else if (tree->search.anchors & PREGf_GPOS_FLOAT)
        re_printf("  \\G has variable offset, search from beginning\n");
    else if (tree->search.gofs)
        re_printf("  \\G allows starts up to %zu characters before pos()\n",
                  tree->search.gofs);
    if (tree->search.anchors & PREGf_ANCH_SBOL)
        re_printf("  anchored at start of string\n");
    if (tree->search.anchors & PREGf_ANCH_MBOL)
        re_printf("  anchored at start of line\n");
    if (tree->search.initial_chars)
        re_printf("  combine possible first characters across prefixes\n");
    if (tree->search.start_class < tree->count)
        re_printf("  start class #%u\n", (unsigned)tree->search.start_class);
    for (unsigned i = 0; i < NU_CHECK_SLOTS; i++) {
        const nurex_literal_check *check = &tree->search.checks[i];
        if (check->id) {
            re_printf("  %s #%u %s offset=", i ? "floating" : "fixed",
                      (unsigned)check->id,
                      pv_pretty(sv_newmortal(), nurex_check_text(tree, check),
                                check->bytes, 48, NULL, NULL, PERL_PV_PRETTY_QUOTE
                                | PERL_PV_PRETTY_ELLIPSES | PERL_PV_ESCAPE_NONASCII
                                | (tree->utf8 ? PERL_PV_ESCAPE_UNI : 0)));
            nurex_dump_range(check->offset);
            if (check->assembled)
                re_printf(" assembled from required words");
            if (check->choice)
                re_printf(" shared by all arms of #%u",
                          (unsigned)(tree->choices[check->choice].group.first - 1));
            re_printf("%s\n", check->tail ? " tail" : "");
        }
    }
    DEBUG_OPTIMISE_MORE_r({
        re_printf("\nNode widths after literal joining (before repetition)\n"
                  "  Node   Characters (literal bytes)\n");
        for (U32 i = 0; i < tree->count; i++) {
            const nurex_node *node = tree->nodes[i];
            re_printf("  #%-5u ", (unsigned)i);
            nurex_dump_range(widths[i].body);
            if (node->kind == NU_LITERAL)
                re_printf("  (%u bytes)", (unsigned)NUREX_LITERAL(node).match_length);
            re_printf("\n");
        }
    });
    re_printf("\n");
}
#endif

/* Literal joining changes node widths. Measure the resulting tree
 * and keep the ordinary widths available to every search pass. Lookbehind
 * follows calls under different rules and can reuse the scratch space last. */
void
Perl_nurex_analyze(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_ANALYZE;

    struct nurex_tree *tree = pRExC_state->nurex;
    assert(tree->index_current);
    Newxz(tree->analysis, tree->count, nurex_node_analysis);
    SAVEFREEPV(tree->analysis);

    /* Emission still needs the choice table after the width memo is gone. */
    if (tree->features.alternatives) {
        U32 count = 0;
        for (U32 i = 0; i < tree->count; i++) {
            const nurex_node *node = tree->nodes[i];
            if ((node->kind == NU_CHOICE || node->kind == NU_CAPTURE
                 || node->kind == NU_RESET || node->kind == NU_SCRIPT_RUN
                 || node->kind == NU_ASSERTION || node->kind == NU_ATOMIC)
                && tree->nodes[i + 1]->after < node->after)
                tree->analysis[i].alternatives = ++count;
        }
        if (count) {
            Newxz(tree->choices, count + 1, nurex_choice_plan);
            SAVEFREEPV(tree->choices);
        }
    }

    ENTER;
    nurex_width_entry *memo;
    Newxz(memo, tree->count, nurex_width_entry);
    SAVEFREEPV(memo);
    tree->width = nurex_widths(pRExC_state, memo);
    if (NUREX_PENDING_FOLD(tree)) {
        /* A full fold supplies at most three letters per subject character.
         * Keep an admissible lower bound without planning offsets from it. */
        tree->width.min = tree->width.min / 3 + cBOOL(tree->width.min % 3);
        tree->search.start_class = tree->count;
        if (tree->choices)
            nurex_plan_alternatives(tree);
        if (RExC_seen & REG_CUTGROUP_SEEN)
            nurex_keep_then_branches(tree);
        S_nurex_plan_pending_start(aTHX_ pRExC_state, memo);
        nurex_lookbehind_widths(pRExC_state, memo);
        LEAVE;
        return;
    }
    if (tree->features.group_repeat)
        nurex_plan_repeats(pRExC_state, memo);
    if (tree->choices)
        nurex_plan_alternatives(tree);
    if (RExC_seen & REG_CUTGROUP_SEEN)
        nurex_keep_then_branches(tree);
    nurex_plan_search(pRExC_state, memo);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    DEBUG_TEST_r({
        if (RExC_seen & REG_RECURSE_SEEN)
            re_printf("nurex subroutine widths resolved: %" U32uf "\n",
                      tree->width_calls);
    });
    DEBUG_OPTIMISE_r(nurex_dump_plan(tree, memo));
    nurex_lookbehind_widths(pRExC_state, memo);
    LEAVE;
}
