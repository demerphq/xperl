/*
 *     My dear ship. Is this really necessary?
 *
 *     [Iain M. Banks, _Excession_, Shoot Them Later]
 */

/* Character tests at the two ends of a subtree. Follow live links:
 * the preorder index can still describe the tree before rewriting.
 *
 * An edge lists the possible first (or last) characters on consuming
 * paths. nullable means an empty path is possible. An opaque edge
 * cannot prove disjointness, even when the path can't match empty.
 * Crossing a capture, verb or code block is a separate reason to stop:
 * a failing path may already have done something observable.
 *
 * For example, the first edge of a?b contains both 'a' and 'b'. The
 * optional 'a' lets us reach 'b', which makes the sequence as a whole
 * non-nullable. NU_EDGE_EMPTY means no consuming character to add.
 * The nullable bit answers the separate question of an empty path. */

enum nurex_edge_kind {
    NU_EDGE_EMPTY, NU_EDGE_POINT, NU_EDGE_SET, NU_EDGE_UNION,
    NU_EDGE_UNKNOWN, NU_EDGE_EFFECT
};

struct nurex_edge {
    SV *codepoints;      /* Borrowed class, or a private temporary union */
    SV *narrow;          /* The same for a subject that is not UTF-8, when
                          * /d makes that a different set. Otherwise NULL */
    UV point;
    enum nurex_edge_kind kind;
    bool invert;
    bool narrow_invert;
    bool nullable;
};

/* The set an edge stands for under one of the two rules. */
#define NUREX_EDGE_LIST(edge, for_narrow)                                     \
    ((for_narrow) && (edge)->narrow ? (edge)->narrow : (edge)->codepoints)
#define NUREX_EDGE_INVERT(edge, for_narrow)                                   \
    ((for_narrow) && (edge)->narrow ? (edge)->narrow_invert : (edge)->invert)

/* The values in Posix_class_relations[][], which regen/mk_invlists.pl
 * writes. Its rows and columns are the classes of PL_XPosix_ptrs[],
 * then those of PL_Posix_ptrs[], then the first ones again cut off
 * above code point 255. */
#define NUREX_CLASS_APART   1   /* The two share no code point */
#define NUREX_CLASS_WITHIN  2   /* The row lies within the column */
#define NUREX_CLASS_HOLDS   4   /* The column lies within the row */

/* The row of that table for a list an edge borrowed from a named
 * class, or -1 for any other list. Under the rule for a subject that
 * is not UTF-8 a full class stands for its first 256 code points. */
PERL_STATIC_INLINE int
S_nurex_named_class(pTHX_ const SV *list, bool narrow)
{
    for (int i = 0; i < POSIX_CC_COUNT; i++) {
        if (list == PL_XPosix_ptrs[i])
            return narrow ? 2 * POSIX_CC_COUNT + i : i;
        if (list == PL_Posix_ptrs[i])
            return POSIX_CC_COUNT + i;
    }
    return -1;
}

/* Union just the consuming paths. The caller combines nullability with
 * OR for a choice and AND for a sequence. Each accumulator has one
 * owner. Assigning a finished child to its parent transfers that role.
 * A lone character or class requires no allocation. */
static void
S_nurex_merge_edges(pTHX_ nurex_edge *into, const nurex_edge *other)
{
    PERL_ARGS_ASSERT_NUREX_MERGE_EDGES;

    if (other->kind == NU_EDGE_EMPTY || into->kind == NU_EDGE_EFFECT)
        return;
    if (into->kind == NU_EDGE_EMPTY || other->kind == NU_EDGE_EFFECT) {
        const bool nullable = into->nullable;
        *into = *other;
        into->nullable = nullable;
        return;
    }
    if (into->kind == NU_EDGE_UNKNOWN || other->kind == NU_EDGE_UNKNOWN) {
        into->kind = NU_EDGE_UNKNOWN;
        return;
    }
    if (into->kind == NU_EDGE_POINT && other->kind == NU_EDGE_POINT
        && into->point == other->point)
        return;
    /* Two arms with the same named class, as in (?:(\w)|(\w)), borrow
     * the same list. Its union with itself would copy 1,500 boundaries
     * of \w to arrive at the list it started from. */
    if (into->kind == NU_EDGE_SET && other->kind == NU_EDGE_SET
        && into->codepoints == other->codepoints
        && into->invert == other->invert
        && into->narrow == other->narrow
        && (!into->narrow || into->narrow_invert == other->narrow_invert))
        return;
    /* (?:\d|\w) is \w. When one named class lies within the other, and
     * does so under both rules, keep the larger and build nothing. */
    if (into->kind == NU_EDGE_SET && other->kind == NU_EDGE_SET
        && !into->invert && !other->invert
        && !into->narrow_invert && !other->narrow_invert)
    {
        U8 relation = NUREX_CLASS_WITHIN | NUREX_CLASS_HOLDS;
        for (unsigned narrow = 0; narrow < 2 && relation; narrow++) {
            const int ours = S_nurex_named_class(aTHX_
                                 NUREX_EDGE_LIST(into, narrow), narrow);
            const int theirs = ours < 0 ? -1 : S_nurex_named_class(aTHX_
                                 NUREX_EDGE_LIST(other, narrow), narrow);
            relation &= theirs < 0 ? 0 : Posix_class_relations[ours][theirs];
        }
        if (relation & NUREX_CLASS_HOLDS)
            return;
        if (relation & NUREX_CLASS_WITHIN) {
            const bool nullable = into->nullable;
            *into = *other;
            into->nullable = nullable;
            return;
        }
    }

    /* Once either side has a set of its own for a subject that is not
     * UTF-8, the union keeps one for each rule. If the distinction
     * first appears on the right, seed BOTH lists with the old left
     * side before adding anything from the right. */
    const bool two = into->narrow || other->narrow;
    if (into->kind != NU_EDGE_UNION || (two && !into->narrow)) {
        SV *chars = sv_2mortal(new_invlist_(4));
        SV *narrow = two ? sv_2mortal(new_invlist_(4)) : NULL;
        if (into->kind == NU_EDGE_POINT) {
            chars = add_cp_to_invlist(chars, into->point);
            if (narrow)
                narrow = add_cp_to_invlist(narrow, into->point);
        }
        else {
            invlist_union_maybe_complement_2nd_(NULL, into->codepoints,
                                               into->invert, &chars);
            if (narrow)
                invlist_union_maybe_complement_2nd_(NULL,
                    NUREX_EDGE_LIST(into, true), NUREX_EDGE_INVERT(into, true),
                    &narrow);
        }
        into->codepoints = chars;
        into->narrow = narrow;
        into->kind = NU_EDGE_UNION;
        into->invert = into->narrow_invert = false;
    }
    if (other->kind == NU_EDGE_POINT) {
        into->codepoints = add_cp_to_invlist(into->codepoints, other->point);
        if (into->narrow)
            into->narrow = add_cp_to_invlist(into->narrow, other->point);
    }
    else {
        invlist_union_maybe_complement_2nd_(into->codepoints, other->codepoints,
                                           other->invert, &into->codepoints);
        if (into->narrow)
            invlist_union_maybe_complement_2nd_(into->narrow,
                NUREX_EDGE_LIST(other, true), NUREX_EDGE_INVERT(other, true),
                &into->narrow);
    }
    /* A long sequence of optional, scattered ranges must not keep
     * copying an ever larger list. Losing precision costs a rewrite. */
    if (invlist_len_(into->codepoints) > 512
        || (into->narrow && invlist_len_(into->narrow) > 512))
        into->kind = NU_EDGE_UNKNOWN;
}

/* The characters a class can match, when the pattern alone settles
 * them. A shorthand such as \w under /d follows Unicode rules for a
 * UTF-8 subject and ASCII rules otherwise, so its edge carries a set
 * for each. A locale class is not known until the match. */
static bool
S_nurex_class_edge(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                   nurex_edge *edge)
{
    PERL_ARGS_ASSERT_NUREX_CLASS_EDGE;

    if (node->kind == NU_SET) {
        const resolved_regclass *set = &tree->classes[NUREX_SET_ID(node)];
        /* The set of a class compiled under /i already holds every
         * character that folds to one of its members. A member that
         * matches several characters is kept apart from the set, and
         * such a class is left alone. */
        if (nurex_repeat_rewrite_atom(tree, node)
            || (node->literal_form == NU_LITERAL_CLASS
                && nurex_fixed_set(set)))
        {
            edge->codepoints = set->codepoints;
            edge->invert = set->invert;
        }
        else {
            /* Under /d a class such as [\w.] or [^\s=] is one set for
             * a UTF-8 subject and another for a byte subject. Some
             * members count only in UTF-8, and the bytes above ASCII
             * can all count otherwise. Both sets are exact, so the
             * complement of each is too. */
            const U8 bytes = ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared;
            if (node->literal_form != NU_LITERAL_CLASS
                || !set->depends || !set->codepoints || set->locale
                || set->posixl || (set->flags & ~bytes) || set->locale_only
                || set->runtime_defns || set->multi_matches)
                return false;
            SV *wide = set->codepoints;
            SV *narrow = set->codepoints;
            if (set->utf8_only) {
                wide = NULL;
                invlist_union_(set->codepoints, set->utf8_only, &wide);
                sv_2mortal(wide);
            }
            if (set->flags & bytes) {
                narrow = NULL;
                invlist_union_(set->codepoints, PL_UpperLatin1, &narrow);
                sv_2mortal(narrow);
            }
            if (!invlist_len_(wide) || !invlist_len_(narrow))
                return false;
            edge->codepoints = wide;
            edge->invert = set->invert;
            edge->narrow = narrow;
            edge->narrow_invert = set->invert;
        }
    }
    else if (node->kind == NU_POSIX) {
        const bool invert = node->op >= NPOSIXD;
        const U8 op = invert ? node->op - (NPOSIXD - POSIXD) : node->op;
        const U8 cls = NUREX_POSIX_ID(node);
        if (op == POSIXL)
            return false;
        edge->codepoints = op == POSIXA ? PL_Posix_ptrs[cls] : PL_XPosix_ptrs[cls];
        edge->invert = invert;
        if (op == POSIXD) {
            edge->narrow = PL_Posix_ptrs[cls];
            edge->narrow_invert = invert;
        }
    }
    else
        return false;
    edge->kind = NU_EDGE_SET;
    return true;
}

/* The characters that can match the first character of a literal under
 * /i, when that is an ASCII one: a mortal set, or NULL if they are not
 * known. The set may hold a character the rules in force exclude, such
 * as Kelvin sign under /aa. A caller may rely on what is absent from
 * it, not on what is present.
 *
 * A subject character that folds to several can match the start of a
 * literal, as a ligature matches "st", and then the first character
 * is neither s nor S. When the literal starts with such a sequence
 * the set takes every character that folds to several, whatever its
 * fold begins with. Picking out the ones for this letter would mean
 * folding each of them on every compile. Nothing under locale rules
 * is described. */
static SV *
S_nurex_folded_first(pTHX_ const struct nurex_tree *tree, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLDED_FIRST;

    assert(node->kind == NU_LITERAL);
    const U32 len = NUREX_LITERAL(node).match_length;
    const bool simple = node->op == EXACTFS;
    if (!len || node->op == EXACTFL || node->op == EXACTFLU8
        || (!simple && !isEXACTFish(node->op))
        || (simple && node->fold_charset == REGEX_LOCALE_CHARSET))
        return NULL;
    const U8 *s = (const U8 *)tree->literals + NUREX_OFFSET(node);
    const U8 *end = s + len;
    if (!isASCII(*s))
        return NULL;
    SV *set = add_cp_to_invlist(NULL, toUPPER_A(*s));
    set = add_cp_to_invlist(set, toLOWER_A(*s));
    /* The only ASCII letters that fold with something else. */
    if (toLOWER_A(*s) == 'k')
        set = add_cp_to_invlist(set, KELVIN_SIGN);
    else if (toLOWER_A(*s) == 's')
        set = add_cp_to_invlist(set, LATIN_SMALL_LETTER_LONG_S);
    else
        assert(!HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(*s));

    if (!simple && ((len >= 2 && nurex_sharp_s_pair(s[0], s[1]))
        || (tree->utf8 ? is_MULTI_CHAR_FOLD_utf8_safe(s, end)
                       : is_MULTI_CHAR_FOLD_latin1_safe(s, end))))
        invlist_union_(set, PL_HasMultiCharFold, &set);
    return sv_2mortal(set);
}

/* A sequence contributes characters through its first mandatory child
 * in the requested direction. Every arm of a choice contributes, even
 * after a nonempty arm. A quantifier can add an empty path to either.
 *
 * A caller that only asks which character is consumed next passes
 * NU_EDGE_THROUGH. A capture or an atomic group then counts as the
 * choice inside it, and a lookaround, anchor or boundary as an empty
 * path. Without it those end the analysis, since a caller that moves
 * or merges what it has examined must not cross them.
 *
 * NU_EDGE_ENDS is for a caller that asks what a character given back
 * would meet. Nothing can be consumed where \z holds, and where $ or
 * \Z holds only a newline can. The first is reported as an empty edge
 * that is not nullable, the second as a newline. Such an edge does not
 * say that a character follows at all.
 *
 * NU_EDGE_FOLDS admits text and classes compiled under /i. Only a
 * caller that leaves the pattern's text where it is may pass it. Two
 * pieces that fold match one piece at a time, so /f(?=i)i/i does not
 * match the ligature U+FB01. Take the lookahead away and the printed
 * pattern reads /fi/i, which does. */
#define NU_EDGE_LAST    1   /* the last character, not the first */
#define NU_EDGE_THROUGH 2
#define NU_EDGE_ENDS    4   /* with THROUGH: an end of string test is a path too */
#define NU_EDGE_FOLDS   8

/* An edge that names the characters a path must start with. */
#define NUREX_EDGE_IS_KNOWN(edge)                                             \
    (!(edge)->nullable && ((edge)->kind == NU_EDGE_POINT                      \
                           || (edge)->kind == NU_EDGE_SET                     \
                           || (edge)->kind == NU_EDGE_UNION))
static nurex_edge
S_nurex_edge_of(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                unsigned how, unsigned depth)
{
    PERL_ARGS_ASSERT_NUREX_EDGE_OF;

    const bool last = cBOOL(how & NU_EDGE_LAST);

    nurex_edge edge = { .kind = NU_EDGE_UNKNOWN, .nullable = true };
    if (depth >= 64 || node->repeat_min > node->repeat_max)
        return edge;
    if (!node->repeat_max) {
        edge.kind = NU_EDGE_EMPTY;
        return edge;
    }
    switch (node->kind) {
        case NU_LITERAL: {
            const U32 len = NUREX_LITERAL(node).match_length;
            /* Text without a character that folds matches as written. */
            if (node->op != EXACT
                && !((how & NU_EDGE_FOLDS) && node->op == EXACT_NF))
            {
                if (last || !(how & NU_EDGE_FOLDS))
                    return edge;
                edge.codepoints = nurex_folded_first(tree, node);
                if (!edge.codepoints)
                    return edge;
                edge.kind = NU_EDGE_SET;
                break;
            }
            if (!len)
                return edge;
            const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
            if (last)
                p = tree->utf8 ? utf8_hop_back(p + len, -1, p) : p + len - 1;
            edge.kind = NU_EDGE_POINT;
            edge.point = tree->utf8 ? valid_utf8_to_uv(p, NULL) : *p;
            break;
        }
        case NU_SET:
        case NU_POSIX:
            if (node->kind == NU_SET && !(how & NU_EDGE_FOLDS)
                && node->literal_form == NU_LITERAL_CLASS
                && (NUREX_TEXT(node).class_flags & RXf_PMf_FOLD))
                return edge;
            if (!nurex_class_edge(tree, node, &edge))
                return edge;
            break;
        case NU_CAPTURE:
        case NU_ATOMIC:
            if (!(how & NU_EDGE_THROUGH)) {
                if (node->kind == NU_CAPTURE)
                    edge.kind = NU_EDGE_EFFECT;
                return edge;
            }
            /* FALLTHROUGH */
        case NU_CHOICE:
        case NU_SEQUENCE: {
            const bool sequence = node->kind == NU_SEQUENCE;
            edge.kind = NU_EDGE_EMPTY;
            edge.nullable = sequence;
            for (const nurex_node *part = last ? node->last_child : node->first_child;
                 part; part = last ? part->prev : part->next)
            {
                const nurex_edge child = nurex_edge_of(tree, part, how, depth + 1);
                nurex_merge_edges(&edge, &child);
                if (sequence) {
                    edge.nullable = child.nullable;
                    if (!child.nullable)
                        break;
                }
                else
                    edge.nullable |= child.nullable;
            }
            edge.nullable |= !node->repeat_min;
            return edge;
        }
        case NU_RESET:
        case NU_VERB:
        case NU_EVAL:
        case NU_CALL:
            edge.kind = NU_EDGE_EFFECT;
            return edge;
        case NU_ASSERTION:
            /* A call in a lookaround dies if it re-enters its group with
             * no progress. In /(?!a)(?!(?R))b|/ the (?!a) keeps that call
             * from being made at an 'a', so do not look past it to the
             * 'b'. A verb that a block returns can end the search from
             * inside a lookaround that fails, so that must not be left
             * out either, and nor may a property that is not defined. */
            if (node->has_effect) {
                edge.kind = NU_EDGE_EFFECT;
                return edge;
            }
            /* FALLTHROUGH */
        case NU_ANCHOR:
        case NU_BOUNDARY:
            /* These test the position and leave it where it was. */
            if (!(how & NU_EDGE_THROUGH))
                return edge;
            edge.kind = NU_EDGE_EMPTY;
            if ((how & NU_EDGE_ENDS) && node->kind == NU_ANCHOR
                && !node->quantified
                && (node->op == EOS || node->op == SEOL || node->op == MEOL))
            {
                edge.nullable = false;
                if (node->op != EOS) {
                    edge.kind = NU_EDGE_POINT;
                    edge.point = '\n';
                }
            }
            return edge;
        default:
            return edge;
    }
    edge.nullable = !node->repeat_min;
    return edge;
}

#ifdef DEBUGGING
/* Print what is known about the first and the last character the
 * pattern can match. */
static void
S_nurex_dump_edges(pTHX_ const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_DUMP_EDGES;

    for (unsigned last = 0; last < 2; last++) {
        const nurex_edge edge = nurex_edge_of(tree, tree->root, last ? NU_EDGE_LAST : 0, 0);
        re_printf("Nu-regex %s character: ", last ? "last" : "first");
        switch (edge.kind) {
            case NU_EDGE_EMPTY: re_printf("empty"); break;
            case NU_EDGE_POINT: re_printf("U+%04" UVXf, edge.point); break;
            case NU_EDGE_SET:
            case NU_EDGE_UNION:
                re_printf("%sset (%" UVuf " boundaries)",
                          edge.invert ? "inverted " : "",
                          (UV)invlist_len_(edge.codepoints));
                break;
            case NU_EDGE_UNKNOWN: re_printf("unknown"); break;
            case NU_EDGE_EFFECT: re_printf("effect"); break;
        }
        re_printf("%s\n", edge.nullable ? " (may be empty)" : "");
    }
}
#endif
