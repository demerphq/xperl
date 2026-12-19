/* Nu-regex literal joining, quantifier algebra and subtree replacement. */

#ifdef PERL_EXT_RE_BUILD
#  include "re_top.h"
#endif

#include "EXTERN.h"
#ifdef PERL_NUREX
#define PERL_IN_REGEX_ENGINE
#define PERL_IN_REGCOMP_ANY
#define PERL_IN_REGCOMP_NUREX_REWRITE_C
#endif
#include "perl.h"

#ifdef PERL_NUREX
#  ifdef PERL_IN_XSUB_RE
#    include "re_comp.h"
#  else
#    include "regcomp.h"
#  endif
#  include "invlist_inline.h"
#  include "unicode_constants.h"
#  include "regcomp_internal.h"
#  include "regcomp_nurex_inline.h"

/* Only characters absent from every fold can join either an exact or
 * a folded neighbour. This excludes parts of multi-character folds. */
static void
S_nurex_mark_nonfolding(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_MARK_NONFOLDING;

    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        if (node->kind != NU_LITERAL || !node->match_length
            || (node->op != EXACTF && node->op != EXACTFU && node->op != EXACTFAA))
            continue;

        const U8 *p = (const U8 *)tree->literals + node->value;
        const U8 *end = p + node->match_length;
        for (; p < end; p += tree->utf8 ? UTF8SKIP(p) : 1) {
            if (nurex_in_fold(tree, p, end))
                break;
        }
        if (p == end)
            node->op = EXACT_NF;
    }
}

static U16
S_nurex_join_op(U16 op)
{
    PERL_ARGS_ASSERT_NUREX_JOIN_OP;

    switch (op) {
        case EXACT:
        case EXACT_NF:
        case EXACTF:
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
 * Move the suffix to the next EXACT node if joining would exceed 255
 * bytes. Check again at the new boundary for overlapping folds. */
static void
S_nurex_split_fold(struct nurex_tree *tree, nurex_node *first,
                   nurex_node *next, bool utf8)
{
    PERL_ARGS_ASSERT_NUREX_SPLIT_FOLD;

    const U8 *pool = (const U8 *)tree->literals;
    const U8 *start = pool + first->value;
    const U8 *end = pool + tree->used;
    const U8 *split = pool + next->value;
    const U8 *right = split + next->match_length;
    for (;;) {
        const U8 *p = split;
        const U8 *boundary = split;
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
        if (boundary == start || right - boundary > U8_MAX)
            return;
        split = boundary;
    }
    if (split != pool + next->value) {
        first->match_length = split - start;
        next->value = split - pool;
        next->match_length = right - split;
        if (first->op == EXACTFUP || first->op == EXACTFAA_NO_TRIE
            || first->op == EXACTFL)
            next->op = first->op;
        if (!utf8 && next->op == EXACTFU
            && nurex_contains_ss((const char *)split, next->match_length))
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

    const U8 *start = (const U8 *)tree->literals + left->value;
    const U8 *boundary = (const U8 *)tree->literals + right->value;
    const U8 *end = (const U8 *)tree->literals + tree->used;
    const bool independent = nurex_ascii_fold(tree, left);
    bool next_independent = nurex_ascii_fold(tree, right);

    /* An isolated s can still join the following dependent atom. */
    if (next_independent && right->length == 1 && *boundary == 's'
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
        if (!op || node->quantified)
            return 0;
        if (previous) {
            nurex_node *first = tree->nodes[previous];
            assert(first->value + first->match_length == node->value);
            const U16 prior = nurex_join_op(first->op);
            if ((op == EXACT_NF || prior == EXACT_NF)
                && op != EXACTFL && prior != EXACTFL)
            {
                if (node->length > (U32)U8_MAX - first->match_length)
                    return id;
                if (prior == EXACT_NF)
                    first->op = node->op;
            }
            else if (op == prior) {
                if (node->length > (U32)U8_MAX - first->match_length) {
                    if (op != EXACT)
                        nurex_split_fold(tree, first, node, utf8);
                    return id;
                }
                if (op == EXACTF && nurex_separate_depends(tree, first, node))
                    return id;
                const char *boundary = tree->literals + node->value;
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
            first->match_length += node->length;
            node->match_length = 0;
            tree->features.joined = true;
            return previous;
        }
        return id;
    }

    /* Every other node is a boundary. Its children can still join within
     * independent sequences, including within a capture or a repeated body. */
    const U32 incoming = previous;
    const bool transparent = node->kind == NU_SEQUENCE
                          || (node->kind == NU_CHOICE && !node->quantified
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
    }
    return transparent ? previous : 0;
}

static bool
S_nurex_removed_by_joining(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_REMOVED_BY_JOINING;

    return node->absorbed
        || (node->kind == NU_LITERAL && !node->quantified
            && node->length && !node->match_length);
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

/* Publish a dense preorder view for the next pass. Follow parent links
 * back up so a deeply nested pattern needs no auxiliary traversal stack.
 * The cached parent index of each open node leads to the previous one. */
static void
S_nurex_index_tree(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_INDEX_TREE;

    U32 parent = 0;
    U32 count = 0;
    nurex_node *node = tree->root;
    while (node) {
        if (count == tree->capacity && !nurex_grow_index(tree))
            Perl_croak(aTHX_ "Nu-regex tree too large");
        const U32 id = count++;
        tree->nodes[id] = node;
        node->parent = parent;
        if (node->kind == NU_CAPTURE)
            tree->captures[node->value].node = id;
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

/* Detach absorbed leaves and groups, then publish the new index. */
static void
S_nurex_rewrite_tree(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_REWRITE_TREE;

    struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node * const *old = tree->nodes;
    const U32 old_count = tree->count;
    if (!tree->features.joined)
        return;
    assert(!tree->choices && !tree->analysis && !tree->current);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    for (U32 i = 0; i < old_count; ) {
        nurex_node *source = old[i];
        if (nurex_removed_by_joining(source)) {
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  parse #%u [%u,%u) %s removed (%u nodes)\n",
                (unsigned)source->origin, (unsigned)source->start,
                (unsigned)source->end, nurex_kind_name(source->kind),
                (unsigned)(source->after - i)));
            nurex_detach(source);
            i = source->after;
            continue;
        }

        i++;
    }
    nurex_index_tree(tree);
    DEBUG_OPTIMISE_MORE_r({
        re_printf("Nu-regex literal rewrite %u -> %u nodes\n",
                  (unsigned)old_count, (unsigned)tree->count);
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            re_printf("  parse #%u -> node #%u [%u,%u) %s\n",
                      (unsigned)node->origin, (unsigned)id,
                      (unsigned)node->start, (unsigned)node->end,
                      nurex_kind_name(node->kind));
        }
    });
}

void
Perl_nurex_rewrite(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_REWRITE;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (tree->features.folds)
        nurex_mark_nonfolding(tree);
    if (tree->used && tree->count > 3)
        nurex_join_literals(tree, 0, 0, UTF);
    nurex_rewrite_tree(pRExC_state);
}

#endif /* PERL_NUREX */
