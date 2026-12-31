/* Shared operations on the tree. The parser builds the links and
 * preorder index together. nurex_append_child() installs only the
 * links. The parser records the end of the subtree when it closes
 * the node. Queries taking an array of nodes expect valid preorder
 * intervals for the version of the tree they inspect. */
#ifndef PERL_REGCOMP_NUREX_INLINE_H
#define PERL_REGCOMP_NUREX_INLINE_H

/* Report the tree to the debugging engine's recorder after a compile
 * stage.  This is here and not in regcomp_nurex.h because perl.h includes
 * that header and then undefines its macros for code outside the core,
 * which includes the re extension. */
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
#  define NUREX_AST(tree, stage) STMT_START {                  \
    if ((tree)->debug_ast)                                     \
        (tree)->debug_ast(aTHX_ (tree), (stage));                \
} STMT_END
#else
#  define NUREX_AST(tree, stage) NOOP
#endif

/* Keep the kind check on the pointer so that the field is an lvalue.
 * Pass a pointer expression without side effects. A singleton class can
 * still need its original set when the pattern upgrades to UTF-8. */
#define NUREX_FIELD(n, k)       (assert((n)->kind == (k)), (n))->u
#define NUREX_LITERAL(n)        NUREX_FIELD(n, NU_LITERAL).text
#define NUREX_OFFSET(n)         NUREX_LITERAL(n).offset
#define NUREX_CAPTURE_ID(n)     NUREX_FIELD(n, NU_CAPTURE).capture
#define NUREX_ATOMIC_RUN(n)     NUREX_FIELD(n, NU_SCRIPT_RUN).atomic_run
#define NUREX_WIDE_SEQUENCE(n) NUREX_FIELD(n, NU_WIDE_SEQUENCE).wide_sequence
#define NUREX_FOLD_CLASS_RUN(n) NUREX_FIELD(n, NU_FOLD_CLASS_RUN).fold_run
#define NUREX_POSIX_ID(n)       NUREX_FIELD(n, NU_POSIX).posix
#define NUREX_BOUNDARY(n)       NUREX_FIELD(n, NU_BOUNDARY).boundary
#define NUREX_VERB(n)           NUREX_FIELD(n, NU_VERB).verb.type
#define NUREX_IS_VERB_OR_FOLD_BREAK(n) \
    ((n)->kind == NU_VERB || ((n)->kind == NU_BOUNDARY \
                                && NUREX_BOUNDARY(n) == NU_FOLD_BREAK))
#define NUREX_LABEL(n)          NUREX_FIELD(n, NU_VERB).verb.label
#define NUREX_EVAL(n)           NUREX_FIELD(n, NU_EVAL).eval
#define NUREX_EVAL_ID(n)        NUREX_EVAL(n).index
#define NUREX_ASSERTION(n)      NUREX_FIELD(n, NU_ASSERTION).assertion.kind
#define NUREX_LEAST(n)          NUREX_FIELD(n, NU_ASSERTION).assertion.least
#define NUREX_BYTE_LEAST(n)     NUREX_FIELD(n, NU_ASSERTION).assertion.byte_least
#define NUREX_BYTE_MOST(n)      NUREX_FIELD(n, NU_ASSERTION).assertion.byte_most
#define NUREX_ABSOLUTE_START(n) NUREX_FIELD(n, NU_ANCHOR).absolute_start

/* The rules in a DEFINE, and a group that is repeated {0}, only run in
 * a call. */
#define NUREX_ONLY_CALLED(node)                                              \
    (!(node)->repeat_max                                                     \
     || ((node)->kind == NU_CONDITIONAL                                      \
         && NUREX_REF(node).predicate == NU_DEFINE))

/* A capture under {0} still has a buffer and can be called. An
 * inverted repeat range fails even when its maximum is zero. */
#define NUREX_DISCARD_ZERO_REPEAT(n) \
    (!(n)->repeat_min && !(n)->repeat_max && (n)->last_capture == (n)->capture_floor)

#define NUREX_REF(n) \
    (assert((n)->kind == NU_BACKREF || (n)->kind == NU_CALL \
            || (n)->kind == NU_CONDITIONAL), (n))->u.ref
#define NUREX_REF_NUMBER(n) \
    (assert((n)->kind == NU_BACKREF || (n)->kind == NU_CALL), (n))->u.ref.number

/* The fewest words worth a trie when an arm goes on after its word and the
 * trie is only part of a choice, or has an empty word. A trie costs more
 * than a branch when the first arm matches. With fewer words, what it saves
 * on the other arms often does not make up for that. */
#define NUREX_JUMP_WORDS_MIN 3

#define NUREX_PENDING_FOLD(tree) ((tree)->pending_fold)

/* See Perl_nurex_measure_starts() */
#define NUREX_MEASURES_STARTS(tree) \
     ((tree)->features.explicit_folds || (tree)->features.empty_test)
#define NUREX_FOLD_BRACKET_BARRIER(node) \
     (!nurex_fold_class_joins(node) \
      && ((node)->written_class \
          || ((node)->pending_fold_bracket && (node)->kind != NU_LITERAL)))
#define NUREX_PENDING_FOLD_BRACKET(tree, node) \
     (NUREX_PENDING_FOLD(tree) && NUREX_FOLD_BRACKET_BARRIER(node))

#define NUREX_TEXT(n) \
    (assert((n)->kind == NU_SET || (n)->kind == NU_LITERAL \
            || (n)->kind == NU_CODEPOINT), (n))->u.text
#define NUREX_SET_ID(n) \
    (assert((n)->kind == NU_SET || ((n)->kind == NU_LITERAL \
             && (n)->literal_form == NU_LITERAL_CLASS)), (n))->u.text.set

#ifdef DEBUGGING
/* Where the source has the arms of a class with print_arms set. A NU_SET
 * has no other use for these fields. */
#  define NUREX_ARMS_START(n)  NUREX_TEXT(n).codepoint
#  define NUREX_ARMS_END(n)    NUREX_TEXT(n).offset
#endif

/* Register the tree once with SAVEDESTRUCTOR_X. A grow can move any
 * of these tables, so even on a croak we must fetch their addresses
 * from the tree at cleanup time. The nodes themselves never move. */
PERL_STATIC_INLINE void
S_nurex_free_node_storage(pTHX_ void *arg)
{
    PERL_ARGS_ASSERT_NUREX_FREE_NODE_STORAGE;

    struct nurex_tree *tree = (struct nurex_tree *)arg;
    PERL_UNUSED_CONTEXT;
    Safefree(tree->nodes);
    Safefree(tree->classes);
    Safefree(tree->captures);
    struct nurex_node_slab *slab = tree->node_slabs;
    while (slab) {
        struct nurex_node_slab *next = slab->next;
        Safefree(slab);
        slab = next;
    }
}

PERL_STATIC_INLINE bool
S_nurex_grow_index(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_GROW_INDEX;

    const Size_t max_nodes = MIN(Size_t_MAX / sizeof(*tree->nodes), U32_MAX);
    if (tree->capacity > max_nodes / 2)
        return false;
    const U32 capacity = 2 * tree->capacity;
    Renew(tree->nodes, capacity, nurex_node *);
    tree->capacity = capacity;
    return true;
}

PERL_STATIC_INLINE nurex_node *
S_nurex_alloc_node(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_ALLOC_NODE;

    if (tree->slab_next == tree->slab_end) {
        /* Keep the first slabs small enough for the allocator to serve
         * them from its cache of recently freed blocks. Most patterns
         * need no more. */
        const U32 capacity = tree->small_slabs < 3 ? 9 : 64;
        if (capacity == 9)
            tree->small_slabs++;
        struct nurex_node_slab *slab;
        const Size_t header = STRUCT_OFFSET(struct nurex_node_slab, first);
        Newxc(slab, header + capacity * sizeof(nurex_node), char,
              struct nurex_node_slab);
        slab->next = tree->node_slabs;
        tree->node_slabs = slab;
        tree->slab_next = (nurex_node *)((char *)slab + header);
        tree->slab_end = tree->slab_next + capacity;
    }
    nurex_node *node = tree->slab_next++;
    Zero(node, 1, nurex_node);
    return node;
}

PERL_STATIC_INLINE void
S_nurex_append_child(nurex_node *parent, nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_APPEND_CHILD;

    node->up = parent;
    node->prev = parent->last_child;
    node->next = NULL;
    if (node->prev)
        node->prev->next = node;
    else
        parent->first_child = node;
    parent->last_child = node;
}

PERL_STATIC_INLINE bool
S_nurex_is_lookbehind(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IS_LOOKBEHIND;

    return node->kind == NU_ASSERTION
        && (NUREX_ASSERTION(node) == NU_POSITIVE_LOOKBEHIND
         || NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKBEHIND);
}

PERL_STATIC_INLINE bool
S_nurex_contains_ss(const char *text, U16 len)
{
    PERL_ARGS_ASSERT_NUREX_CONTAINS_SS;

    for (U16 i = 1; i < len; i++) {
        if (text[i - 1] == 's' && text[i] == 's')
            return TRUE;
    }
    return FALSE;
}

/* Reserve a long link before emitting an arm or repeated body that
 * could fill the remaining half of a short link. A maximum-sized literal
 * is the largest atom, apart from joined folding text, which needs its
 * own size. Allow as much again for wrappers and control flow.
 * The link checks still use the actual size after emission. */
PERL_STATIC_INLINE bool
S_nurex_needs_long_link(nurex_node * const *nodes, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_NEEDS_LONG_LINK;

    const U32 allowance = 2 * (NODE_STEP_REGNODE + STR_SZ(U8_MAX));
    const U32 end = nodes[id]->after;
    U32 room = U16_MAX / 2;
    if (end - id > room / allowance)
        return true;
    room -= (end - id) * allowance;
    for (U32 i = id; i < end; i++) {
        if (nodes[i]->kind == NU_FOLD_CLASS_RUN) {
            const U32 extra = NUREX_FOLD_CLASS_RUN(nodes[i]).count - 1;
            if (extra > room / allowance)
                return true;
            room -= extra * allowance;
        }
        if (nodes[i]->kind != NU_LITERAL
            || NUREX_LITERAL(nodes[i]).match_length <= U8_MAX)
            continue;
        const U32 size = 2 * STR_SZ(NUREX_LITERAL(nodes[i]).match_length);
        if (size > room)
            return true;
        room -= size;
    }
    return false;
}

/* A plain group occupying an entire arm can supply its own arms in
 * source order. The last inner sequence ends where the next outer one
 * starts. Keep captures, quantified groups and continuations intact. */
PERL_STATIC_INLINE U32
S_nurex_leaf_arm(nurex_node * const *nodes, U32 arm, U32 after)
{
    PERL_ARGS_ASSERT_NUREX_LEAF_ARM;

    while (arm < after && arm + 1 < nodes[arm]->after) {
        const nurex_node *group = nodes[arm + 1];
        if (group->kind != NU_CHOICE || group->quantified
            || group->after != nodes[arm]->after)
            break;
        arm += 2;
    }
    return arm;
}

PERL_STATIC_INLINE U32
S_nurex_next_arm(nurex_node * const *nodes, U32 arm, U32 after, bool nested)
{
    PERL_ARGS_ASSERT_NUREX_NEXT_ARM;

    const U32 next = nodes[arm]->after;
    return nested ? nurex_leaf_arm(nodes, next, after) : next;
}

/* The first unquantified literal is a prefix. Joining leaves its source
 * siblings in place, so step over them to find the continuation. */
struct nurex_arm {
    U32 prefix, continuation;
};

PERL_STATIC_INLINE nurex_arm
S_nurex_arm_prefix(nurex_node * const *nodes, U32 arm)
{
    PERL_ARGS_ASSERT_NUREX_ARM_PREFIX;

    const U32 first = arm + 1;
    const U32 end = nodes[arm]->after;
    if (first == end || nodes[first]->kind != NU_LITERAL
        || nodes[first]->quantified
        || !NUREX_LITERAL(nodes[first]).match_length)
    {
        const nurex_arm empty = { 0, first };
        return empty;
    }

    U32 next = first + 1;
    while (next < end && nodes[next]->kind == NU_LITERAL
           && !NUREX_LITERAL(nodes[next]).match_length && !nodes[next]->quantified)
        next++;
    const nurex_arm prefix = { first, next };
    return prefix;
}

/* EXACTF keeps a sharp s as one byte until the subject is known.
 * With a UTF-8 subject, s followed by sharp s and sharp s followed
 * by s both fold to sss. The raw bytes hide the ss across the join. */
PERL_STATIC_INLINE bool
S_nurex_sharp_s_pair(U8 left, U8 right)
{
    PERL_ARGS_ASSERT_NUREX_SHARP_S_PAIR;

    return (left == LATIN_SMALL_LETTER_SHARP_S && isALPHA_FOLD_EQ(right, 's'))
        || (right == LATIN_SMALL_LETTER_SHARP_S && isALPHA_FOLD_EQ(left, 's'));
}

/* A /d word made up of ASCII characters can use Unicode rules unless
 * it contains ss, which must not match a sharp s in a byte subject. */
PERL_STATIC_INLINE bool
S_nurex_ascii_fold(const struct nurex_tree *tree, const nurex_node *word)
{
    PERL_ARGS_ASSERT_NUREX_ASCII_FOLD;

    const char *text = tree->literals + NUREX_OFFSET(word);
    for (U32 i = 0; i < NUREX_LITERAL(word).match_length; i++) {
        if (!isASCII(UCHARAT(text + i)))
            return false;
    }
    return !nurex_contains_ss(text, NUREX_LITERAL(word).match_length);
}

PERL_STATIC_INLINE U16
S_nurex_trie_word_type(const struct nurex_tree *tree, const nurex_node *word)
{
    PERL_ARGS_ASSERT_NUREX_TRIE_WORD_TYPE;

    /* A trie has no fold boundary around one of its words. */
    if (NUREX_PENDING_FOLD_BRACKET(tree, word))
        return 0;

    /* Joined folding text can need an LEXACTF, which has no trie. */
    if (NUREX_LITERAL(word).match_length > U8_MAX)
        return 0;
    if (word->op == EXACTFS)
        return S_simple_fold_trie_type((regex_charset) word->fold_charset,
                                       tree->literals + NUREX_OFFSET(word),
                                       NUREX_LITERAL(word).match_length,
                                       tree->utf8);
    if (word->op == EXACTF) {
        /* A full-fold trie would let a /d arm share a fold on byte input. */
        if (tree->pending_fold_bytes)
            return 0;
        return nurex_ascii_fold(tree, word) ? EXACTFU : 0;
    }
    /* Unicode promotion can leave a sharp s in an EXACTFUP byte word.
     * The trie's byte folder cannot expand it into two characters. */
    if (!tree->utf8 && word->op == EXACTFUP
        && memchr(tree->literals + NUREX_OFFSET(word), LATIN_SMALL_LETTER_SHARP_S,
                  NUREX_LITERAL(word).match_length))
        return 0;
    return TRIE_TYPE(word->op);
}

PERL_STATIC_INLINE U32
S_nurex_conditional_first_arm(nurex_node * const *nodes, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_CONDITIONAL_FIRST_ARM;

    const U8 predicate = NUREX_REF(nodes[id]).predicate;
    return predicate == NU_TEST_ASSERTION || predicate == NU_TEST_EVAL
           ? nodes[id + 1]->after : id + 1;
}

PERL_STATIC_INLINE bool
S_nurex_exact_character(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_EXACT_CHARACTER;

    if (node->op != EXACT || !NUREX_LITERAL(node).match_length)
        return false;
    if (!tree->utf8 || NUREX_LITERAL(node).match_length == 1)
        return NUREX_LITERAL(node).match_length == 1;

    const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(node);
    /* regrepeat can compare every byte of one Unicode character. */
    return NUREX_LITERAL(node).match_length == UTF8SKIP(text)
        && !UTF8_IS_SUPER(text, text + NUREX_LITERAL(node).match_length);
}

PERL_STATIC_INLINE bool
S_nurex_simple_repeat(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_SIMPLE_REPEAT;

    if (node->kind == NU_LITERAL && node->op == EXACTFS) {
        const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(node);
        const U32 len = NUREX_LITERAL(node).match_length;
        /* One character matches one, however many bytes each takes. */
        return tree->utf8
            ? len && len == UTF8SKIP(text) && !UTF8_IS_SUPER(text, text + len)
            : len == 1;
    }
    if (node->kind == NU_LITERAL && node->op == EXACT)
        return nurex_exact_character(tree, node);
    /* One folded character above Latin-1 takes several bytes. These
     * opcodes hold text that is already folded, so a single character
     * here matches a single character of the subject. The others leave
     * folding to the matcher, where one character can still expand. */
    if (node->kind == NU_LITERAL && tree->utf8
        && NUREX_LITERAL(node).match_length > 1
        && (node->op == EXACTFU || node->op == EXACTFU_REQ8
            || node->op == EXACTFAA || node->op == EXACTFLU8))
    {
        const U8 *text = (const U8 *)tree->literals + NUREX_OFFSET(node);
        return NUREX_LITERAL(node).match_length == UTF8SKIP(text)
            && NUREX_LITERAL(node).length == NUREX_LITERAL(node).match_length;
    }
    /* \R is left out. CRLF is one line break but two characters, and
     * a simple repeat gives back one character at a time. */
    return node->kind == NU_SET || node->kind == NU_CLASS
        || node->kind == NU_CODEPOINT || node->kind == NU_POSIX
        || (node->kind == NU_LITERAL && NUREX_LITERAL(node).length == 1
            && !(isEXACTFish(node->op)
                 && UCHARAT(tree->literals + NUREX_OFFSET(node))
                    == LATIN_SMALL_LETTER_SHARP_S));
}

/* Give a plain backreference the length and text of its group. Build
 * with -DNUREX_OPTIMIZE_BACKREF_WIDTH=0 to treat it as any text. */
#ifndef NUREX_OPTIMIZE_BACKREF_WIDTH
#  define NUREX_OPTIMIZE_BACKREF_WIDTH 1
#endif

/* A backreference that compares characters exactly, to a group that
 * is the only one with its number. When it matches, it matches a value
 * the group captured, so it has that group's length and, for a group
 * that is one word, that word. Folding can change the length. A named
 * reference or one under branch reset can mean several groups. */
PERL_STATIC_INLINE bool
S_nurex_plain_backref(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_PLAIN_BACKREF;

    return NUREX_OPTIMIZE_BACKREF_WIDTH && node->kind == NU_BACKREF
        && node->op == REF && tree->single_captures && NUREX_REF(node).target;
}

PERL_STATIC_INLINE bool
S_nurex_in_fold(pTHX_ const struct nurex_tree *tree, const U8 *p, const U8 *end)
{
    PERL_ARGS_ASSERT_NUREX_IN_FOLD;

    const UV cp = tree->utf8 ? utf8_to_uv_or_die(p, end, NULL) : *p;
    return cp <= U8_MAX ? IS_IN_SOME_FOLD_L1(cp)
                         : invlist_contains_cp_(PL_in_some_fold, cp);
}

/* The set alone says which characters the class matches: one character
 * at a time, whatever the subject's encoding or the locale. */
PERL_STATIC_INLINE bool
S_nurex_fixed_set(const resolved_regclass *set)
{
    PERL_ARGS_ASSERT_NUREX_FIXED_SET;

    return set->codepoints && invlist_len_(set->codepoints)
        && !set->locale && !set->depends && !set->posixl && !set->flags
        && !set->utf8_only && !set->locale_only && !set->runtime_defns
        && !set->multi_matches;
}

/* Whether a class has a property that was not defined when the pattern was
 * compiled. The match looks it up when it gets to the test, and dies if it is
 * still not defined. */
PERL_STATIC_INLINE bool
S_nurex_is_late_set(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IS_LATE_SET;

    return node->kind == NU_SET
        && tree->classes[NUREX_SET_ID(node)].runtime_defns;
}

/* Whether the letters in a class can join letters beside them, or those of
 * another iteration, to match one character that folds to several. This is
 * the one place that decides it for regcomp_nurex_fold.inc. A class that
 * is written in the pattern matches one whole character, so the answer is
 * no outside (*fold_classes:...), unless the class is the alternation of
 * its members, as under /ii with PERL_FOLD_II=1. A class whose members all
 * have the same fold is a literal by now, and is that letter. Classes that
 * the pass makes out of alternatives have no node, and always join. */
PERL_STATIC_INLINE bool
S_nurex_fold_class_joins(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_CLASS_JOINS;

    return node->fold_classes || node->open_class
        || (node->kind != NU_SET && !node->written_class);
}

/* A repeated atom must consume one character with no capture, folding,
 * or runtime-dependent behaviour. Its iterations have no choices to retry. */
PERL_STATIC_INLINE bool
S_nurex_repeat_rewrite_atom(const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_REPEAT_REWRITE_ATOM;

    if (node->kind == NU_LITERAL)
        return nurex_exact_character(tree, node);
    if (node->kind == NU_CLASS)
        return node->op == REG_ANY || node->op == SANY;
    /* \d under /u or /a names a fixed set. Under /d and /l the set
     * depends on the subject or the locale. */
    if (node->kind == NU_POSIX)
        return node->op == POSIXU || node->op == POSIXA
            || node->op == NPOSIXU || node->op == NPOSIXA;
    if (node->kind != NU_SET || node->literal_form != NU_LITERAL_CLASS
        || (NUREX_TEXT(node).class_flags & RXf_PMf_FOLD))
        return false;
    return nurex_fixed_set(&tree->classes[NUREX_SET_ID(node)]);
}

/* Compile with -DNUREX_OPTIMIZE_PURE_RETRIES=0 to merge retries only
 * in patterns made of plain text, classes and anchors. */
#ifndef NUREX_OPTIMIZE_PURE_RETRIES
#  define NUREX_OPTIMIZE_PURE_RETRIES 1
#endif

/* A continuation can see the same position more than once. For example,
 * (?:a{2,3}){2} can run a following code block at 6, 5, 5 and 4. Only
 * the two attempts at 5 are candidates for merging. The caller must
 * first establish that both splits leave the same observable state.
 * Here we ask whether the rest of the pattern can count attempts. */
PERL_STATIC_INLINE bool
S_nurex_can_merge_retries(const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_CAN_MERGE_RETRIES;

    /* A second attempt from the same position, with the same captures
     * and loop counts, fails the same way unless something records or
     * reacts to the attempt itself. (?{...}) sees each try, and
     * a verb changes what a failure does. \K and \G are left out with
     * them, since the matcher keeps state for both outside the capture
     * buffers. Captures, backreferences, assertions and calls only read
     * state that backtracking restores. */
    if (tree->retries_counted)
        return false;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if (!NUREX_OPTIMIZE_PURE_RETRIES) {
            if (node->kind == NU_CHOICE || node->kind == NU_SEQUENCE)
                continue;
            if (node->kind == NU_LITERAL ? node->op != EXACT
                : (node->kind != NU_ANCHOR
                   && !((node->kind == NU_CLASS || node->kind == NU_SET)
                        && nurex_repeat_rewrite_atom(tree, node))))
                return false;
        }
        /* An optimistic block gives up any say in how often it runs. */
        if ((node->kind == NU_EVAL
             && !NUREX_EVAL(node).optimistic)
            || node->kind == NU_VERB
            || (node->kind == NU_ANCHOR
                && (node->op == KEEPS || node->op == GPOS)))
            return false;
    }
    return true;
}

PERL_STATIC_INLINE const char *
S_nurex_check_text(const struct nurex_tree *tree, const nurex_literal_check *check)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_TEXT;

    if (!check->bytes)
        return "";
    if (check->assembled)
        return SvPVX(check->assembled);
    return tree->literals + NUREX_OFFSET(tree->nodes[check->id]) + check->skip;
}

/* Whether a match has room for the text at its least offset.
 * nurex_install_search() leaves a text out that has none. */
PERL_STATIC_INLINE bool
S_nurex_check_fits(const struct nurex_tree *tree, const nurex_literal_check *check)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_FITS;

    return check->offset.min <= tree->width.min
        && check->chars <= tree->width.min - check->offset.min;
}

/* Whether 'wanted' is found wherever 'check' is, so that a search for 'check'
 * is one for both. In aa(?:b|c)*aad the "aad" implies an "aa" after the first
 * two letters, and not the "aa" at the start. */
PERL_STATIC_INLINE bool
S_nurex_check_implies(pTHX_ const struct nurex_tree *tree,
                      const nurex_literal_check *check, const nurex_literal_check *wanted)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_IMPLIES;

    if (!wanted->chars || wanted->chars > check->chars)
        return false;

    /* How many characters of 'check' can come before 'wanted'. Both offsets
     * can be close to the greatest number, so do not add. */
    SSize_t most = check->chars - wanted->chars;
    SSize_t least = MAX(wanted->offset.min - check->offset.min, 0);
    if (wanted->tail) {
        if (!check->tail)
            return false;
        least = MAX(least, most);
    }
    if (wanted->offset.max != OPTIMIZE_INFTY) {
        if (check->offset.max == OPTIMIZE_INFTY)
            return false;
        most = MIN(most, wanted->offset.max - check->offset.max);
    }
    if (least > most)
        return false;

    /* One search of that part is enough. A text can be very long. */
    const char * const text = nurex_check_text(tree, check);
    const char * const part = nurex_check_text(tree, wanted);
    const char *first = text + least;
    const char *last = text + most;
    if (tree->utf8) {
        first = (const char *)utf8_hop((const U8 *)text, least);
        last = (const char *)utf8_hop((const U8 *)first, most - least);
    }
    return ninstr(first, MIN(last + wanted->bytes, text + check->bytes),
                  part, part + wanted->bytes) != NULL;
}

#ifdef DEBUGGING
PERL_STATIC_INLINE const char *
S_nurex_kind_name(U16 kind)
{
    PERL_ARGS_ASSERT_NUREX_KIND_NAME;

    static const char * const kinds[] = {
        "choice", "capture", "branch reset", "sequence", "literal", "class", "set",
        "backref", "conditional", "call", "assertion", "atomic", "anchor",
        "boundary", "verb", "posix", "linebreak", "grapheme", "codepoint",
        "eval", "script_run", "fold_class_run", "wide_sequence"
    };
    return kinds[kind];
}

#endif

#endif
