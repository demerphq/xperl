/*
 *     I am not being obtuse.
 *     You are being paranoid.
 *
 *     [Iain M. Banks, _Excession_]
 */

/* The nurex parser.
 *
 * It reads the pattern once, left to right, and builds a tree with one
 * node for each group, literal, class, anchor and so on. A group holds
 * one NU_SEQUENCE for each alternative, and a sequence holds its
 * pieces in order. A quantifier is not a node: it is recorded on the
 * node it applies to, in repeat_min, repeat_max and quantifier_mode.
 *
 * The parser decides little about how to match. Where the syntax and
 * the flags in force settle the instruction for a leaf, such as \d
 * under /a, it records that instruction on the node. Otherwise it
 * records what was written and where in the source each node came
 * from, so that later passes can report errors and print the pattern
 * back. It does leave out a few things that can have no effect, such
 * as a second empty alternative or a group around nothing, so that
 * the later passes do not have to look through them.
 *
 * Many tokens, escapes and bracketed classes are read by the helpers
 * the old compiler uses in regcomp.c, so that the two agree on syntax
 * and diagnostics wherever they share a reader. That is also why the
 * parse position, the flags and the capture counters live in
 * RExC_state_t and not in the tree.
 *
 * Nodes are appended in preorder. tree->nodes[] indexes them in that
 * order, node->parent is the index of the enclosing node, and
 * node->after is the index just past the node's subtree. nurex_open()
 * starts a node as a child of the one being built and nurex_close()
 * completes it. */

/* Shape of a split separator before rewriting. These are parser result
 * bits, alongside ONLY_START_ANCHOR, which also admits a written \A. */
#define NU_WRITTEN_EMPTY 0x800
#define NU_LONE_CARET    0x1000

/* Another such bit. Something in the construct cannot match, because of a
 * repeat with its least count above its greatest. That takes no text, but it
 * is not what the warnings about repeats of nothing are for, unless there is
 * no text in what it repeats either. */
#define NU_CANNOT_MATCH  0x2000

static bool
S_nurex_is_quantifier(const char *s, const char *e, bool utf8)
{
    return isNON_BRACE_QUANTIFIER(*s)
        || (*s == '{' && S_regcurly_extended(s, e, NULL, true, utf8));
}

/* Whether the pattern has a code block that is not optimistic, wherever it
 * is. The blocks were located before parsing, those of an interpolated
 * qr// among them, so the answer is known before the parser gets there. */
static bool
S_nurex_runs_strict_code(const RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_RUNS_STRICT_CODE;

    const struct reg_code_blocks *blocks = pRExC_state->code_blocks;
    for (int i = 0; blocks && i < blocks->count; i++) {
        bool optimistic;
        PERL_UNUSED_RESULT(nurex_parse_eval_mode(RExC_start + blocks->cb[i].start,
                                                 RExC_end, &optimistic));
        if (!optimistic)
            return true;
    }
    return false;
}

/* Allocate the tree and its first tables for one compilation and
 * register them for release. The node table is sized from the length
 * of the pattern and can grow. The literal pool starts with room for
 * the pattern's own bytes. */
static void
S_nurex_begin(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_BEGIN;

    const STRLEN len = RExC_end - RExC_start;
    /* The literal pool starts with room for the pattern bytes. Neither
     * the number of captures nor the number of classes follows from the
     * size of a literal, so allocate those tables on first use. */
    if (len > (U32_MAX - 2) / 2 || len > Size_t_MAX - sizeof(struct nurex_tree))
        FAIL("Regexp out of space");
    /* Allow a node per byte plus a few groups and sequences. Keep
     * the smaller estimate for short patterns, including the two
     * nodes for an empty pattern. Both the index and arena can grow. */
    const U32 capacity = MIN(2 * len + 2, MIN(len + 8, 1024));
    struct nurex_tree *tree;
    Newxc(tree, sizeof(*tree) + len, char, struct nurex_tree);
    SAVEFREEPV(tree);
    /* Every field starts as zero, NULL or false, so that one added
     * later has a defined value before the pass that sets it. The
     * literal bytes after the struct are written before they are
     * read. */
    Zero(tree, 1, struct nurex_tree);
    SAVEDESTRUCTOR_X(S_nurex_free_node_storage, tree);
    Newx(tree->nodes, capacity, nurex_node *);
    tree->literals = (char *)(tree + 1);
    tree->capacity = capacity;
    tree->literal_capacity = (U32)len;
    tree->source_utf8 = tree->utf8 = UTF;
    /* Nothing is parsed yet, so the flag can only come from the caller. */
    tree->retries_counted = (RExC_seen & REG_PESSIMIZE_SEEN)
                         || nurex_runs_strict_code(pRExC_state);
#ifdef DEBUGGING
    tree->source = RExC_start;
    tree->outer_xx = cBOOL(RExC_flags & RXf_PMf_EXTENDED_MORE);
#endif
    pRExC_state->nurex = tree;
}

/* Start a node of the given kind as the last child of the node being
 * built, and make it the node being built. 'start' is where its text
 * begins in the pattern. Every nurex_open() is paired with a
 * nurex_close(). */
static nurex_node *
S_nurex_open(pTHX_ RExC_state_t *pRExC_state, enum nurex_kind kind,
             const char *start)
{
    PERL_ARGS_ASSERT_NUREX_OPEN;

    struct nurex_tree *tree = pRExC_state->nurex;
    /* A short named character escape can expand to a long sequence. */
    if (tree->count >= tree->capacity && !nurex_grow_index(tree))
        FAIL("Regexp out of space");
    if (kind == NU_SEQUENCE && tree->count > tree->current + 1)
        tree->features.alternatives = true;
    if (kind == NU_BACKREF || kind == NU_CALL || kind == NU_CONDITIONAL)
        tree->features.references = true;
    if (kind == NU_ASSERTION)
        tree->features.assertions = true;
    nurex_node *node = nurex_alloc_node(tree);
    if (tree->count)
        nurex_append_child(tree->nodes[tree->current], node);
    else
        tree->root = node;
    tree->nodes[tree->count] = node;
    node->parent = tree->current;
#ifdef DEBUGGING
    node->origin = tree->count;
#endif
    node->kind = kind;
    node->clear_captures = RExC_clear_capture_mode;
    const bool simple = FOLD_SIMPLE;
    node->full_fold = FOLD && !simple;
    if (RExC_flags & RXf_PMf_FOLD_FULL)
        tree->features.explicit_folds = true;
    node->fold_classes = RExC_in_fold_classes && FOLD && !simple;
    if (node->fold_classes || (simple && kind == NU_LITERAL))
        node->fold_charset = get_regex_charset(RExC_flags);
    if (kind == NU_BACKREF)
        node->simple_backref = simple;
    node->start = (U32)(start - pRExC_state->start);
    node->repeat_min = node->repeat_max = 1;
    node->quantifier_mode = NU_GREEDY;
    node->capture_floor = (U16)(RExC_npar - 1);
    tree->current = tree->count++;
    return node;
}

/* Finish the node being built: record where its text and its subtree
 * end and which capture was the last one opened inside it, then go back
 * to building its parent. */
static void
S_nurex_close(RExC_state_t *state)
{
    PERL_ARGS_ASSERT_NUREX_CLOSE;

    struct nurex_tree *tree = state->nurex;
    nurex_node *node = tree->nodes[tree->current];
    node->end = (U32)(state->parse - state->start);
    node->after = tree->count;
    node->last_capture = (U16)(state->npar - 1);
    tree->current = node->parent;
}

/* The end of the run of ASCII word characters at p. These can go into
 * one literal node as they stand: none is a metacharacter and none needs
 * decoding. */
static const char *
S_nurex_word_end(const char *p, const char *end)
{
    PERL_ARGS_ASSERT_NUREX_WORD_END;

    while (p < end && isWORDCHAR_A(*p) && UVCHR_IS_INVARIANT(UCHARAT(p)))
        p++;
    return p;
}

/* Parse the name and closing delimiter of \k<name>, \k'name', \k{name},
 * \g{name} or (?P=name). The caller has consumed the opening. The name
 * is kept and resolved to a group when references are bound, since the
 * group may not have been seen yet. */
static void
S_nurex_parse_named_backref(pTHX_ RExC_state_t *pRExC_state,
                            const char *start, char close)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_NAMED_BACKREF;

    if (close == '}') {
        while (isBLANK(*RExC_parse))
            RExC_parse_inc_by(1);
    }

    char * const name_start = RExC_parse;
    SV *name = reg_scan_name(pRExC_state, REG_RSN_RETURN_NAME);
    const U32 name_end = RExC_parse - RExC_start;
    if (close == '}') {
        while (isBLANK(*RExC_parse))
            RExC_parse_inc_by(1);
    }
    if (RExC_parse == name_start || *RExC_parse != close) {
        if (close == ')')
            vFAIL("Sequence ?P=... not terminated");
        /* diag_listed_as: Sequence \%s... not terminated in regex;
           marked by <-- HERE in m/%s/ */
        vFAIL2("Sequence %.3s... not terminated", start);
    }
    RExC_parse_inc_by(1);

    nurex_node *node = nurex_open(pRExC_state, NU_BACKREF, start);
    NUREX_REF(node).name = name;
    NUREX_REF(node).end = name_end;
    node->op = S_backref_op(pRExC_state, TRUE);
    nurex_close(pRExC_state);
}

/* Parse a backreference that begins with a backslash: \1, \g1, \g{1},
 * \g-1, \g{-1}, or one of the named forms, which are passed on. A
 * numbered reference is stored as an absolute capture number. */
static void
S_nurex_parse_backref(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_BACKREF;

    const char * const start = RExC_parse;
    const char *p = start + 1;
    if (*p == 'k') {
        char close = p[1];
        switch (close) {
            case '<':
                close = '>';
                break;
            case '{':
                close = '}';
                break;
            case '\'':
                break;
            default:
                RExC_parse_inc_by(2);
                /* diag_listed_as: Sequence \%s... not terminated in regex;
                   marked by <-- HERE in m/%s/ */
                vFAIL("Sequence \\k... not terminated");
        }
        RExC_parse_inc_by(3);
        nurex_parse_named_backref(pRExC_state, start, close);
        return;
    }
    const bool explicit_ref = *p == 'g';
    if (explicit_ref)
        p++;
    const bool braced = explicit_ref && *p == '{';
    if (braced) {
        do {
            p++;
        } while (p < RExC_end && isBLANK(*p));
    }
    const bool relative = explicit_ref && *p == '-';
    if (relative)
        p++;
    if (braced && !isDIGIT(*p)) {
        RExC_parse_inc_by(3);
        nurex_parse_named_backref(pRExC_state, start, '}');
        return;
    }
    if (explicit_ref && !isDIGIT(*p)) {
        RExC_parse_set((char *)p);
        vFAIL("Unterminated \\g... pattern");
    }
    /* The caller sends only \k, \g and a nonzero digit here. */
    if (!isDIGIT(*p) || (!explicit_ref && *p == '0'))
        FAIL("panic: regex escape is not a backreference");

    char *end;
    I32 number = backref_value(p, RExC_end, &end);
    if (end) {
        if (braced) {
            if (!memchr(end, '}', RExC_end - end)) {
                RExC_parse_set(end);
                vFAIL("Unterminated \\g{...} pattern");
            }
            while (end < RExC_end && isBLANK(*end))
                end++;
            if (*end != '}') {
                RExC_parse_set(end);
                vFAIL2("Sequence \\%s... not terminated", "g{");
            }
            end++;
        }
        RExC_parse_set(end);
    }
    if (number == 0 || number == I32_MAX)
        RExC_parse_set((char *)p);
    if (number == 0)
        vFAIL("Reference to invalid group 0");
    if (number > U16_MAX)
        vFAIL("Reference to nonexistent group");

    /* A relative reference counts capture numbers, which the arms of a
     * branch reset share, so it is fixed here as an absolute one. */
    if (relative) {
        if (number >= RExC_logical_npar) {
            RExC_parse_set((char *)p);
            vFAIL("Reference to nonexistent or unclosed group");
        }
        number = RExC_logical_npar - number;
    }

    nurex_node *node = nurex_open(pRExC_state, NU_BACKREF, start);
    NUREX_REF_NUMBER(node) = (U16)number;
#ifdef DEBUGGING
    /* Keep the written number, including a relative minus sign. Binding
     * may turn it into a different physical capture number. */
    if (!braced)
        nurex_note_spelling(pRExC_state, start + 1, RExC_parse, NU_REF_DIGITS);
#endif
    node->op = S_backref_op(pRExC_state, FALSE);
    NUREX_REF(node).end = RExC_parse - RExC_start;
    nurex_close(pRExC_state);
}

/* Recognise what follows an opening parenthesis when it selects a
 * lookaround, an atomic group, a script run or a capture clearing mode,
 * in either the (?=...) or the (*pla:...) spelling. On a match the
 * cursor moves past the prefix. A verb form may also be written with no
 * body, as in (*atomic), so a closing parenthesis is accepted in place
 * of the colon and left for the caller. */
static enum nurex_group_prefix
S_nurex_parse_group_prefix(const char **cursor, const char *end)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_GROUP_PREFIX;

    static const struct {
        const char *text;
        STRLEN length;
        enum nurex_group_prefix kind;
    } prefixes[] = {
        { STR_WITH_LEN("?="), NU_POSITIVE_LOOKAHEAD },
        { STR_WITH_LEN("?!"), NU_NEGATIVE_LOOKAHEAD },
        { STR_WITH_LEN("?<="), NU_POSITIVE_LOOKBEHIND },
        { STR_WITH_LEN("?<!"), NU_NEGATIVE_LOOKBEHIND },
        { STR_WITH_LEN("?>"), NU_ATOMIC_GROUP },
        { STR_WITH_LEN("*pla:"), NU_POSITIVE_LOOKAHEAD },
        { STR_WITH_LEN("*positive_lookahead:"), NU_POSITIVE_LOOKAHEAD },
        { STR_WITH_LEN("*nla:"), NU_NEGATIVE_LOOKAHEAD },
        { STR_WITH_LEN("*negative_lookahead:"), NU_NEGATIVE_LOOKAHEAD },
        { STR_WITH_LEN("*plb:"), NU_POSITIVE_LOOKBEHIND },
        { STR_WITH_LEN("*positive_lookbehind:"), NU_POSITIVE_LOOKBEHIND },
        { STR_WITH_LEN("*nlb:"), NU_NEGATIVE_LOOKBEHIND },
        { STR_WITH_LEN("*negative_lookbehind:"), NU_NEGATIVE_LOOKBEHIND },
        { STR_WITH_LEN("*atomic:"), NU_ATOMIC_GROUP },
        { STR_WITH_LEN("*sr:"), NU_SCRIPT_GROUP },
        { STR_WITH_LEN("*script_run:"), NU_SCRIPT_GROUP },
        { STR_WITH_LEN("*asr:"), NU_ATOMIC_SCRIPT_GROUP },
        { STR_WITH_LEN("*atomic_script_run:"), NU_ATOMIC_SCRIPT_GROUP },
        { STR_WITH_LEN("*clear_capture_mode:"), NU_CLEAR_GROUP },
        { STR_WITH_LEN("*retain_capture_mode:"), NU_RETAIN_GROUP },
        { STR_WITH_LEN("*" FOLD_CLASSES_NAME ":"), NU_FOLD_CLASSES_GROUP },
        { STR_WITH_LEN("*" FOLD_CLASSES_SHORT_NAME ":"), NU_FOLD_CLASSES_GROUP }
    };

    const char *p = *cursor;
    if (*p != '?' && *p != '*')
        return NU_NO_GROUP_PREFIX;
    for (Size_t i = 0; i < C_ARRAY_LENGTH(prefixes); i++) {
        const STRLEN len = prefixes[i].length;
        if ((STRLEN)(end - p) >= len) {
            if (memEQ(p, prefixes[i].text, len)) {
                *cursor = p + len;
                return prefixes[i].kind;
            }
            if (*p == '*' && p[len - 1] == ')'
                && memEQ(p, prefixes[i].text, len - 1))
            {
                *cursor = p + len - 1;
                return prefixes[i].kind;
            }
        }
    }
    return NU_NO_GROUP_PREFIX;
}

#ifdef DEBUGGING
/* Trace the input before descending into an atom. A failed parse never
 * reaches the tree dump, and diagnostics can move RExC_parse backwards. */
static void
S_nurex_cursor(pTHX_ RExC_state_t *pRExC_state, U32 id, const char *action)
{
    PERL_ARGS_ASSERT_NUREX_CURSOR;

    const struct nurex_tree *tree = pRExC_state->nurex;
    if (RExC_lastparse != RExC_parse) {
        re_printf("%s |%5zd| ",
            pv_pretty(tree->cursor, RExC_parse, RExC_end - RExC_parse, 24,
                      "", "", PERL_PV_ESCAPE_UNI_DETECT | PERL_PV_ESCAPE_RE
                      | PERL_PV_PRETTY_ELLIPSES | PERL_PV_PRETTY_LTGT
                      | PERL_PV_PRETTY_EXACTSIZE),
            RExC_parse - RExC_start);
        RExC_lastparse = RExC_parse;
    }
    else
        re_printf("%24s |     | ", "");
    const nurex_node *node = tree->nodes[id];
    int indent = 0;
    for (const nurex_node *p = node->up; p; p = p->up)
        indent += 2;
    re_printf("#%-5u %*s%s", (unsigned)id, indent, "", action);
    if (node->kind == NU_LITERAL && node->literal_form != NU_LITERAL_BYTES)
        re_printf(" U+%04" UVXf, (UV)NATIVE_TO_UNI(NUREX_TEXT(node).codepoint));
    else if (node->kind == NU_LITERAL) {
        re_printf(" %s", pv_pretty(tree->cursor, tree->literals + NUREX_OFFSET(node),
                   NUREX_LITERAL(node).length, 32, NULL, NULL, PERL_PV_PRETTY_QUOTE
                   | PERL_PV_PRETTY_ELLIPSES | PERL_PV_ESCAPE_NONASCII
                   | (tree->utf8 ? PERL_PV_ESCAPE_UNI : 0)));
    }
    else if (node->kind == NU_CAPTURE) {
        const nurex_capture *cap = &tree->captures[NUREX_CAPTURE_ID(node)];
        re_printf(" physical=%u logical=%u", (unsigned)NUREX_CAPTURE_ID(node),
                  (unsigned)cap->logical);
    }
    re_printf("\n");
}
#  define NUREX_CURSOR(id, action) STMT_START {                            \
        if (pRExC_state->nurex->cursor)                                    \
            nurex_cursor(pRExC_state, (id), (action));                     \
    } STMT_END
#else
#  define NUREX_CURSOR(id, action) NOOP
#endif

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
/* Append the debugger's description of one node to 'row'. 'parsed'
 * says the tree is as the parser left it, when a reference still holds
 * the number it was written with and a code point is not yet encoded. */
static void
S_nurex_ast_row(pTHX_ const struct nurex_tree *tree, const nurex_node *node,
                bool parsed, SV *row)
{
    SV *preview = sv_newmortal();

    sv_catpv(row, nurex_kind_name(node->kind));
    if (node->kind == NU_LITERAL && parsed && node->literal_form != NU_LITERAL_BYTES)
        Perl_sv_catpvf(aTHX_ row, " %s U+%04" UVXf, REGNODE_NAME(node->op),
                  (UV)NATIVE_TO_UNI(NUREX_TEXT(node).codepoint));
    else if (node->kind == NU_LITERAL) {
        Perl_sv_catpvf(aTHX_ row, " %s %s", REGNODE_NAME(node->op),
            pv_pretty(preview, tree->literals + NUREX_OFFSET(node),
                      NUREX_LITERAL(node).match_length, 48, NULL, NULL,
                      PERL_PV_PRETTY_QUOTE | PERL_PV_PRETTY_ELLIPSES
                      | PERL_PV_ESCAPE_NONASCII
                      | (tree->utf8 ? PERL_PV_ESCAPE_UNI : 0)));
    }
    else if (node->kind == NU_CAPTURE)
        Perl_sv_catpvf(aTHX_ row, " $%u", (unsigned)NUREX_CAPTURE_ID(node));
    else if (node->kind == NU_SET)
        Perl_sv_catpvf(aTHX_ row, " class #%u %s", (unsigned)NUREX_SET_ID(node),
            pv_pretty(preview, tree->source + node->start, node->end - node->start,
                      48, NULL, NULL, PERL_PV_PRETTY_QUOTE
                      | PERL_PV_PRETTY_ELLIPSES | PERL_PV_ESCAPE_NONASCII
                      | (tree->source_utf8 ? PERL_PV_ESCAPE_UNI : 0)));
    else if (node->kind == NU_ANCHOR || node->kind == NU_BOUNDARY
             || node->kind == NU_POSIX || node->kind == NU_VERB)
        Perl_sv_catpvf(aTHX_ row, " %s", REGNODE_NAME(node->op));
    else if (node->kind == NU_CALL || node->kind == NU_BACKREF)
        Perl_sv_catpvf(aTHX_ row, " %s #%u", parsed ? "reference" : "target",
                  (unsigned)(parsed ? NUREX_REF_NUMBER(node) : NUREX_REF(node).target));
    else if (node->kind == NU_CODEPOINT)
        Perl_sv_catpvf(aTHX_ row, " U+%04" UVXf, (UV)NATIVE_TO_UNI(NUREX_TEXT(node).codepoint));
    if (node->quantified) {
        Perl_sv_catpvf(aTHX_ row, " {%u", (unsigned)node->repeat_min);
        if (node->repeat_max != node->repeat_min) {
            sv_catpvs(row, ",");
            if (node->repeat_max != REG_INFTY)
                Perl_sv_catpvf(aTHX_ row, "%u", (unsigned)node->repeat_max);
        }
        Perl_sv_catpvf(aTHX_ row, "}%s", node->quantifier_mode == NU_LAZY ? " lazy"
                   : node->quantifier_mode == NU_POSSESSIVE ? " possessive"
                   : node->auto_possessive ? " auto-possessive" : "");
        /* Decisions about a repeat that leave its bounds alone. */
        if (node->local_possessive)
            sv_catpvs(row, " keeps-run");
        if (node->reserve_tail)
            sv_catpvs(row, " reserves-tail");
    }
    if (node->absorbed || (!parsed && node->kind == NU_LITERAL
                          && !NUREX_LITERAL(node).match_length))
        sv_catpvs(row, " (absorbed)");
    /* Once the matcher is known to carry a position inside a fold, each
     * node says whether one can cross its edges. Most cannot. */
    if (tree->pending_fold && !node->pending_fold_apart)
        sv_catpvs(row, " fold-crosses");
    }

/* Report what the parser has changed in the tree since the last report.
 * Each row is compared with the text last printed for its index, so a
 * step carries only the nodes that are new or different. The index is
 * in preorder while parsing, and a dropped group shortens it.
 *
 * A node being built has no end yet and prints '-' there. */
static void
S_nurex_record_parse(pTHX_ RExC_state_t *pRExC_state, U32 id, const char *action)
{
    struct nurex_tree *tree = pRExC_state->nurex;
    AV *const rows = tree->parse_rows;
    const U32 count = MIN(tree->count, 256);
    bool reported = false;
    SV *const row = sv_newmortal();

#  define NUREX_PARSE_HEADER STMT_START {                                   \
        if (!reported) {                                                    \
            re_printf("REDEBUG PARSE STEP %u %u %u %s\n",                   \
                      (unsigned)(RExC_parse - RExC_start), (unsigned)id,    \
                      (unsigned)tree->count, action);                       \
            reported = true;                                                \
        }                                                                   \
    } STMT_END

    /* The header gives the whole node count. Only the first 256 rows
     * are reported, so a step that touches none of them still has to
     * announce itself for the reader to see the tree grow. */
    if (tree->parse_count != tree->count) {
        NUREX_PARSE_HEADER;
        tree->parse_count = tree->count;
    }

    if (av_count(rows) > count)
        av_fill(rows, (SSize_t)count - 1);

    for (U32 i = 0; i < count; i++) {
        const nurex_node *const node = tree->nodes[i];
        U32 depth = 0;
        for (const nurex_node *up = node->up; up; up = up->up)
            depth++;

        Perl_sv_setpvf(aTHX_ row, "%u %u ", (unsigned)node->origin,
                       (unsigned)node->start);
        if (node->after)
            Perl_sv_catpvf(aTHX_ row, "%u", (unsigned)node->end);
        else
            sv_catpvs(row, "-");
        Perl_sv_catpvf(aTHX_ row, " %u ", (unsigned)depth);
        S_nurex_ast_row(aTHX_ tree, node, true, row);

        SV **const old = av_fetch(rows, i, 0);
        if (old && sv_eq(*old, row))
            continue;
        NUREX_PARSE_HEADER;
        re_printf("REDEBUG PARSE NODE %u %" SVf "\n", (unsigned)i, SVfARG(row));
        av_store(rows, i, newSVsv(row));
    }
#  undef NUREX_PARSE_HEADER
}

#  define NUREX_PARSE(id, action) STMT_START {                             \
        if (pRExC_state->nurex->parse_rows)                                \
            S_nurex_record_parse(aTHX_ pRExC_state, (id), (action));       \
    } STMT_END
#else
#  define NUREX_PARSE(id, action) NOOP
#endif

#ifdef DEBUGGING
/* Record how the parser read a source span so the printer need not
 * parse it again. The shared readers also parse temporary buffers whose
 * offsets have no meaning in the original pattern. */
static void
S_nurex_note_spelling(RExC_state_t *state, const char *start,
                      const char *end, U8 kind)
{
    PERL_ARGS_ASSERT_NUREX_NOTE_SPELLING;

    struct nurex_tree *tree = state->nurex;
    if (tree && tree->spelling && tree->source == state->start) {
        assert(start >= tree->source && start <= end && end <= state->end);
        memset(tree->spelling + (start - tree->source), kind, end - start);
    }
}
#endif

/* Parse a quantifier after 'node', if there is one, and record it on the
 * node: the bounds, lazy or possessive, and the end of the node's text.
 * 'flags' says what the node itself can do and the result says the same
 * of the quantified node, in the COUNT_FLAGS bits described
 * at nurex_parse_choice(). A brace that does not form a quantifier is
 * literal text for the next atom and is left where it is. */
static I32
S_nurex_parse_quantifier(pTHX_ RExC_state_t *pRExC_state, nurex_node *node,
                         I32 flags, const char *piece_start)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_QUANTIFIER;

    U32 min = 0, max = REG_INFTY;
#ifdef DEBUGGING
    node->quant_start = (U32)(RExC_parse - RExC_start);
    if (pRExC_state->nurex->cursor && *RExC_parse && strchr("*+?{", *RExC_parse))
        NUREX_CURSOR(node->origin, "quantifier");
#endif
    switch (*RExC_parse) {
        case '*':
            RExC_parse_inc_by(1);
            break;
        case '+':
            min = 1;
            RExC_parse_inc_by(1);
            break;
        case '?':
            max = 1;
            RExC_parse_inc_by(1);
            break;
        case '{': {
            const char *bounds[5];
            if (!S_regcurly_extended(RExC_parse, RExC_end, bounds,
                                      true, cBOOL(UTF))) {
                const char *start = RExC_start + node->start;
                const bool adjacent_escape = RExC_parse - start == 2
                                          && *start == '\\'
                                          && isALPHA_A(start[1]);
                if (!adjacent_escape && (flags & ONLY_START_ANCHOR))
                    return flags;
                bool refuse = adjacent_escape || RExC_strict;
#ifdef PERL_STRICT_HEX_ESCAPES
                /* Had the brace followed \b directly it would have been
                 * parsed with it, so this is /\b {gcb}/x or the same with
                 * a comment. */
                if (node->kind == NU_BOUNDARY)
                    refuse |= NUREX_BOUNDARY(node) == TRADITIONAL_BOUND;
#endif
                if (refuse) {
                    RExC_parse_inc_by(1);
                    vFAIL("Unescaped left brace in regex is illegal here");
                }
                ckWARNreg(RExC_parse + 1, "Unescaped left brace in regex is"
                                          " passed through");
                return flags;
            }
            if (bounds[MIN_S])
                min = get_quantifier_value(pRExC_state, bounds[MIN_S], bounds[MIN_E]);
            if (bounds[MIN_S] == bounds[MAX_S] && bounds[MIN_S])
                max = min;
            else if (bounds[MAX_S])
                max = get_quantifier_value(pRExC_state, bounds[MAX_S], bounds[MAX_E]);
            RExC_parse_inc_by(bounds[RBRACE] + 1 - RExC_parse);
            break;
        }
        default:
            return flags;
    }

    nurex_features *features = &pRExC_state->nurex->features;
    features->quantifiers++;
    if (node->kind == NU_CHOICE || node->kind == NU_CAPTURE || node->kind == NU_RESET)
        features->group_repeat = true;
    node->quantified = true;
    node->repeat_min = min;
    node->repeat_max = max;
    node->postponed = cBOOL(flags & POSTPONED);
    node->not_a_test = cBOOL(flags & NOT_A_TEST);
    node->repeats_verb = cBOOL(flags & HAS_VERB);
    node->cannot_match = cBOOL(flags & NU_CANNOT_MATCH);
    char *end = RExC_parse;
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
    lint_quantifier(pRExC_state, min, max);

    /* A rewrite can remove a fold break or a verb before the width pass
     * sees its quantifier. Both consume no text. Only lint has something
     * against an optional one, and it has another message for that. This comes
     * before the warning about a '?' because of its place. */
    const bool takes_no_text = NUREX_IS_VERB_OR_FOLD_BREAK(node);
    if (takes_no_text && max >= min && (min || !max || max == REG_INFTY))
        ckWARNreg_lint(RExC_parse, RExC_lint,
                       "Quantifier unexpected on zero-length expression");

    if (max < min)
        ckWARNreg_or_fail(RExC_parse, RExC_strict,
                          "Quantifier {n,m} with n > m can't match");
    else if (min == max && *RExC_parse == '?') {
        ckWARNreg_lintn(RExC_parse + 1, RExC_lint,
                        "Useless use of greediness modifier '%c'", '?');
    }
    else if (RExC_lint && min == max && *RExC_parse == '+'
             && lint_has_one_way(pRExC_state))
    {
        FAIL_lintn(RExC_parse + 1,
                   "Useless use of greediness modifier '%c'", '+');
    }
    if (   !takes_no_text && !(flags & (HASWIDTH | POSTPONED | NU_CANNOT_MATCH))
        && max >= min)
    {
        if (max > REG_INFTY / 3)
            ckWARNreg_lintn(RExC_parse, RExC_lint && max == REG_INFTY,
                       "%" UTF8f " matches null string many times",
                       UTF8fARG(UTF, RExC_parse - piece_start, piece_start));
        /* The warning for this comes from nurex_widths() */
        if (RExC_lint && node->last_capture == node->capture_floor
            && (min || !max))
            FAIL_lint(RExC_parse,
                      "Quantifier unexpected on zero-length expression");
    }
    if (*RExC_parse == '?') {
        node->quantifier_mode = NU_LAZY;
        RExC_parse_inc_by(1);
        end = RExC_parse;
    }
    else if (*RExC_parse == '+') {
        node->quantifier_mode = NU_POSSESSIVE;
        pRExC_state->nurex->features.commits = true;
        RExC_parse_inc_by(1);
        end = RExC_parse;
    }
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
    if (S_nurex_is_quantifier(RExC_parse, RExC_end, cBOOL(UTF))) {
        RExC_parse_inc_by(1);
        vFAIL("Nested quantifiers");
    }
    node->end = (U32)(end - RExC_start);
    return max < min
           ? flags & (HASWIDTH | POSTPONED | NU_CANNOT_MATCH) ? NU_CANNOT_MATCH : 0
         : !max ? 0
         : flags & ~(ONLY_START_ANCHOR|NU_WRITTEN_EMPTY|NU_LONE_CARET);
}

/* Reserve 'len' bytes in the literal pool and return their offset. The
 * pool holds the text of every literal node in pattern order, so that
 * adjacent literals can later be joined without copying. */
static U32
S_nurex_literal_space(pTHX_ RExC_state_t *pRExC_state, U16 len)
{
    PERL_ARGS_ASSERT_NUREX_LITERAL_SPACE;

    struct nurex_tree *tree = pRExC_state->nurex;
    assert(len <= U8_MAX);
    if (tree->used > U32_MAX - len)
        FAIL("Regexp out of space");
    const U32 needed = tree->used + len;
    if (needed > tree->literal_capacity) {
        const U32 capacity = tree->literal_capacity > U32_MAX / 2
                           ? U32_MAX : MAX(needed, tree->literal_capacity * 2);
        char *literals;
        Newx(literals, capacity, char);
        SAVEFREEPV(literals);
        Copy(tree->literals, literals, tree->used, char);
        tree->literals = literals;
        tree->literal_capacity = capacity;
    }
    const U32 offset = tree->used;
    tree->used = needed;
    return offset;
}

/* Add a literal node for bytes that can be stored as written. 'token'
 * is where the node's source text starts and 'literal' the first byte
 * to store. They differ only when a backslash escapes the byte. */
static void
S_nurex_save_literal(pTHX_ RExC_state_t *pRExC_state, const char *token,
                     const char *literal, U16 len, const char *end, U8 op)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_LITERAL;

    struct nurex_tree *tree = pRExC_state->nurex;
    const U32 offset = nurex_literal_space(pRExC_state, len);
    nurex_node *node = nurex_open(pRExC_state, NU_LITERAL, token);
    NUREX_OFFSET(node) = offset;
    NUREX_LITERAL(node).length = NUREX_LITERAL(node).match_length = len;
    Copy(literal, tree->literals + offset, len, char);
    node->op = op;
    RExC_parse_set((char *)end);
    nurex_close(pRExC_state);
}

/* Add a literal node for one character given as a code point. Its bytes
 * depend on whether the program will be UTF-8 and on how it folds, which
 * are not known until the whole pattern has been read. Literal
 * normalization writes them into the pool later. */
static void
S_nurex_save_literal_point(pTHX_ RExC_state_t *pRExC_state, const char *start,
                           const char *end, UV value, U8 op,
                           enum nurex_literal_form form)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_LITERAL_POINT;

    nurex_node *node = nurex_open(pRExC_state, NU_LITERAL, start);
    struct nurex_tree *tree = pRExC_state->nurex;
    node->op = op;
    NUREX_TEXT(node).codepoint = value;
    node->literal_form = form;
    tree->has_literal_points = true;
    RExC_parse_set((char *)end);
    nurex_close(pRExC_state);
}

/* Parse literal text that needs no decoding: an escaped punctuation
 * character, a single character with no special meaning, or a run of
 * ASCII word characters. A run is cut at 255 bytes at most, and
 * sooner if that would split a sequence that folds as a unit. If a
 * quantifier follows a run it applies to the last character only, so
 * that character gets a node of its own. */
static I32
S_nurex_parse_literal(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_LITERAL;

    struct nurex_tree *tree = pRExC_state->nurex;
    const char *token = RExC_parse;
    const char *literal = token;
    const char *next;
    const U8 op = FOLD_SIMPLE ? EXACTFS : compute_EXACTish(pRExC_state);
    if (*token == '\\') {
        literal++;
        next = literal + 1;
    }
    else if (isSPACE_A(UCHARAT(token)) || isCNTRL_A(UCHARAT(token))
             || (isPUNCT_A(UCHARAT(token)) && !strchr("()[*+?.^$|\\", *token)))
    {
        /* A bracket that reaches here closes nothing. */
        if (RExC_strict && (*token == ']' || *token == '}'))
            ckWARN2reg(token + 1, "Unescaped literal '%c'", *token);
        /* One after an atom was refused by the parser of quantifiers, so
         * there is nothing before this one. */
        if (RExC_strict && *token == '{') {
            if (RExC_lint)
                FAIL_lint(token + 1, "Unescaped left brace in regex is"
                                     " illegal here");
            else
                ckWARNreg(token + 1, "Unescaped left brace in regex is"
                                     " passed through");
        }
        next = token + 1;
    }
    else {
        next = nurex_word_end(token, token + MIN(RExC_end - token, U8_MAX + 2));
        /* The caller has consumed every metacharacter. */
        if (next == token)
            FAIL("panic: regex metacharacter reached the literal parser");
        if (next - token > U8_MAX) {
            const char *limit = token + U8_MAX;
            if (op == EXACTF || op == EXACTFU || op == EXACTFL) {
                /* An invariant full fold can span up to three bytes. */
                for (const char *p = limit - 2; p < limit; p++) {
                    if (is_MULTI_CHAR_FOLD_latin1_safe(p, next) > (STRLEN)(limit - p)) {
                        limit = p;
                        break;
                    }
                }
            }
            next = limit;
        }
    }

    char *suffix = (char *)next;
    skip_to_be_ignored_text(pRExC_state, &suffix, false);
    I32 prefix_flags = 0;
    if (next - literal > 1
        && S_nurex_is_quantifier(suffix, RExC_end, cBOOL(UTF))) {
        /* The quantifier binds to the last character of the literal. */
        nurex_save_literal(pRExC_state, token, literal,
                           (U16)(next - literal - 1), next - 1, op);
        lint_word(pRExC_state, literal, (U32)(next - literal - 1));
        lint_end_part(pRExC_state, true);
        lint_begin_part(pRExC_state);
        lint_begin_atom(pRExC_state, next - 1);
        token = literal = next - 1;
        prefix_flags = HASWIDTH;
    }
    lint_word(pRExC_state, literal, (U32)(next - literal));

    const U32 id = tree->count;
    nurex_save_literal(pRExC_state, token, literal,
                       (U16)(next - literal), next, op);
    RExC_parse_set(suffix);
    return prefix_flags | nurex_parse_quantifier(pRExC_state, tree->nodes[id],
                                                 HASWIDTH,
                                                 token);
}

/* Decode an escape that names one character: \n, \t and the like, an
 * octal or hexadecimal number, or a control character. Returns false,
 * with nothing consumed, for any other escape, which includes a
 * number that the rule at the digits below makes a backreference. */
static bool
S_nurex_scan_literal_escape(pTHX_ RExC_state_t *pRExC_state,
                            const char *start, UV *codepoint,
                            const char **after)
{
    PERL_ARGS_ASSERT_NUREX_SCAN_LITERAL_ESCAPE;

    char *end = (char *)start + 2;
    UV value;

    switch (start[1]) {
        case 'n': value = '\n'; break;
        case 't': value = '\t'; break;
        case 'r': value = '\r'; break;
        case 'f': value = '\f'; break;
        case 'a': value = '\a'; break;
        case 'e': value = ESC_NATIVE; break;
        case '1': case '2': case '3': case '4':
        case '5': case '6': case '7':
            /* A bare number above 9 denotes octal only if its decimal
             * value has no logical capture at this point in the pattern. */
            {
                const I32 number = backref_value(start + 1, RExC_end, NULL);
                if (number < 10 || number < RExC_logical_npar) {
                    refuse_counted_ref(pRExC_state, start + 1);
                    return FALSE;
                }
            }
            /* FALLTHROUGH */
        case '0': {
            const char * const digits = start + 1;
            STRLEN len = MIN(3, (STRLEN)(RExC_end - digits));
            I32 flags = PERL_SCAN_SILENT_ILLDIGIT | PERL_SCAN_NOTIFY_ILLDIGIT;
            value = grok_oct(digits, &len, &flags, NULL);
            end = (char *)digits + len;
            NUREX_NOTE_SPELLING(pRExC_state, digits, end, NU_OCTAL_DIGITS);
            if ((flags & PERL_SCAN_NOTIFY_ILLDIGIT)
                && end < RExC_end && isDIGIT(*end)
                && (RExC_lint || ckWARN(WARN_REGEXP)))
            {
                const char * const message =
                    form_alien_digit_msg(8, len, end, RExC_end, UTF, false);
                if (RExC_lint)
                    FAIL_lint(end + 1, message);
                else
                    reg_warn_non_literal_string(end + 1, message);
            }
            else {
                if (*digits != '0')
                    refuse_counted_ref(pRExC_state, digits);
                if (len == 3)
                    refuse_digit_after(pRExC_state, end);
            }
            break;
        }
        case 'c': {
            const char *message;
            U32 warning;
            U8 control;
            if (!grok_bslash_c(*end, &control, &message, &warning)) {
                if (end < RExC_end)
                    end += UTF ? UTF8_SAFE_SKIP(end, RExC_end) : 1;
                RExC_parse_set(end);
                vFAIL(message);
            }
            end++;
            if (RExC_lint && isPRINT_A(control))
                FAIL_lint(end, form_clearer_control_msg(end[-1], control));
            else if (message && TO_OUTPUT_WARNINGS(end))
                warn_non_literal_string(end, warning, message);
            value = control;
            break;
        }
        case 'o':
        case 'x': {
            const char *message;
            U32 warning;
            end--;
            const bool ok = start[1] == 'o'
                          ? grok_bslash_o(&end, RExC_end, &value, &message, &warning,
                                         RExC_strict_level, true, false, UTF)
                          : grok_bslash_x(&end, RExC_end, &value, &message, &warning,
                                         RExC_strict_level, true, false, UTF);
            if (!ok) {
                RExC_parse_set(end);
                vFAIL(message);
            }
            if (message)
                warn_escape_or_lint(end, warning, message);
#ifdef DEBUGGING
            if (start[1] == 'x' && start[2] != '{')
                nurex_note_spelling(pRExC_state, start + 1, end, NU_SHORT_HEX);
#endif
            break;
        }
        default:
            return FALSE;
    }

    if (value > MAX_LEGAL_CP)
        vFAIL(form_cp_too_large_msg(16, NULL, 0, value));
    refuse_non_unicode(pRExC_state, value, end);
    *codepoint = value;
    *after = end;
    return TRUE;
}

/* Something in the pattern requires Unicode rules, as a code point above
 * 255 does. From here on /d means /u, though a group with rules of its
 * own, such as (?a:...), keeps them. Nodes already parsed under /d are
 * promoted after parsing, by nurex_promote_pattern(). */
static void
S_nurex_note_unicode_promotion(RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_NOTE_UNICODE_PROMOTION;

    pRExC_state->nurex->promote_unicode = true;
    RExC_uni_semantics = true;
    if (DEPENDS_SEMANTICS)
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
}

/* Add a literal node for one character that matches only itself. */
static void
S_nurex_save_codepoint(pTHX_ RExC_state_t *pRExC_state, const char *start,
                       const char *end, UV value)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_CODEPOINT;

    nurex_save_literal_point(pRExC_state, start, end, value,
                             LOC ? EXACTL : EXACT, NU_LITERAL_POINT);
}

/* Add a literal node for one character under /i. A character above 255
 * in a pattern that is not UTF-8 makes the program UTF-8. */
static void
S_nurex_save_folded_codepoint(pTHX_ RExC_state_t *pRExC_state,
                              const char *start, const char *end, UV value)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_FOLDED_CODEPOINT;

    if (!UTF && value > U8_MAX) {
        pRExC_state->nurex->need_utf8 = true;
        nurex_note_unicode_promotion(pRExC_state);
    }

    nurex_save_literal_point(pRExC_state, start, end, value,
                             FOLD_SIMPLE ? EXACTFS : compute_EXACTish(pRExC_state),
                             NU_LITERAL_FOLD);
}

/* Fold a decoded character for the eventual pattern encoding. The opcode
 * records the atom's charset rules, which may differ from the final scope. */
static U16
S_nurex_encode_folded_point(pTHX_ UV value, bool utf8, U8 *text, U16 *opcode)
{
    PERL_ARGS_ASSERT_NUREX_ENCODE_FOLDED_POINT;

    U16 op = *opcode;
    STRLEN len = 1;
    /* U+0131 is in no fold, but it pairs with I in a Turkic locale. */
    if (op == EXACTFL && value > U8_MAX
        && !is_PROBLEMATIC_LOCALE_FOLD_cp(value)
        && !invlist_contains_cp_(PL_in_some_fold, value))
    {
        op = EXACTL;
        len = uv_to_utf8(text, value) - text;
    }
    else if (op == EXACTFL) {
        /* A fold confined to wide characters is independent of the
         * locale. A byte subject can skip it without a locale warning. */
        if (utf8 && !is_PROBLEMATIC_LOCALE_FOLD_cp(value)
            && invlist_contains_cp_(PL_in_some_fold, value))
        {
            (void)to_uni_fold_flags_(value, text, &len,
                                     FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII);
            op = EXACTFLU8;
        }
        /* These also have a locale-independent wide fold. The repeat
         * matcher expects that form when it looks ahead to this word. */
        else if (utf8 && (value == GREEK_CAPITAL_LETTER_MU
#ifdef LATIN_CAPITAL_LETTER_SHARP_S
                         || value == LATIN_CAPITAL_LETTER_SHARP_S
#endif
#ifdef SURSOLIDUM
                         || value == SURSOLIDUM
#endif
                        ))
            (void)to_uni_fold_flags_(value, text, &len,
                                     FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII);
        else if (utf8)
            len = uv_to_utf8(text, value) - text;
        else
            text[0] = (U8)value;
    }
    else if (op == EXACTF) {
        assert(!utf8);
        text[0] = (U8)value;
    }
    else if (!utf8 && op == EXACTFAA && value == LATIN_SMALL_LETTER_SHARP_S) {
        op = EXACTFAA_NO_TRIE;
        text[0] = (U8)value;
    }
    else if (UNICODE_IS_SUPER(value) || UNICODE_IS_SURROGATE(value)) {
        /* There is no case mapping. Keep the folding opcode so the
         * matcher's warnings are the same as for the original literal. */
        assert(utf8);
        len = uv_to_utf8(text, value) - text;
    }
    else if (!utf8 && value == MICRO_SIGN) {
        /* Let the matcher fold this value to a character above Latin-1. */
        if (op == EXACTFU)
            op = EXACTFUP;
        text[0] = (U8)value;
    }
    else {
        const U32 flags = FOLD_FLAGS_FULL
                        | (op == EXACTFAA ? FOLD_FLAGS_NOMIX_ASCII : 0);
        const UV folded = to_uni_fold_flags_(value, text, &len, flags);
        if (!utf8 && !UVCHR_IS_INVARIANT(folded)) {
            assert(folded <= U8_MAX && len == UTF8SKIP(text));
            text[0] = (U8)folded;
            len = 1;
        }
    }

    *opcode = op;
    return (U16)len;
}

/* Parse one literal character that is not ASCII, with or without a
 * backslash before it. */
static void
S_nurex_parse_codepoint(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_CODEPOINT;

    const char * const start = RExC_parse;
    const char * const literal = start + (*start == '\\');
    STRLEN len = 1;
    const UV value = UTF ? utf8_to_uv_or_die((const U8 *)literal,
                                            (const U8 *)RExC_end, &len)
                         : UCHARAT(literal);
    lint_characters(pRExC_state, &value, 1);
    if (FOLD)
        nurex_save_folded_codepoint(pRExC_state, start, literal + len, value);
    else
        nurex_save_codepoint(pRExC_state, start, literal + len, value);
}

/* Parse an escape that names one character, and add the node for it.
 * Returns false if the escape is of some other kind. Under "use bytes"
 * a character above 255 becomes one arm holding its UTF-8 bytes, so a
 * quantifier still applies to the whole sequence. */
static bool
S_nurex_parse_literal_escape(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_LITERAL_ESCAPE;

    const char * const start = RExC_parse;
    const char *end;
    UV value;
    if (!nurex_scan_literal_escape(pRExC_state, start, &value, &end))
        return FALSE;
    if (value > U8_MAX && IN_BYTES) {
        resolved_regclass resolved = { 0 };
        if (UNICODE_IS_PERL_EXTENDED(value) && TO_OUTPUT_WARNINGS(end))
            ckWARN2_non_literal_string(end, packWARN(WARN_PORTABLE),
                                       PL_extended_cp_format, value);
        RExC_parse_set((char *)end);
        add_octet_choice(&resolved, value, NULL);
        nurex_save_class_choices(pRExC_state, start, &resolved);
        return TRUE;
    }
    lint_characters(pRExC_state, &value, 1);
    if (FOLD) {
        nurex_save_folded_codepoint(pRExC_state, start, end, value);
    }
    else if (UVCHR_IS_INVARIANT(value)) {
        const char byte = (char)value;
        nurex_save_literal(pRExC_state, start, &byte, 1, end,
                           FOLD_SIMPLE ? EXACTFS : compute_EXACTish(pRExC_state));
    }
    else {
        if (value > U8_MAX) {
            if (!UTF && !LOC && !UNICODE_IS_PERL_EXTENDED(value))
                pRExC_state->nurex->need_utf8 = TRUE;
            nurex_note_unicode_promotion(pRExC_state);
            if (UNICODE_IS_PERL_EXTENDED(value) && TO_OUTPUT_WARNINGS(end))
                ckWARN2_non_literal_string(end, packWARN(WARN_PORTABLE),
                                           PL_extended_cp_format, value);
        }
        nurex_save_codepoint(pRExC_state, start, end, value);
    }
    return TRUE;
}

/* Map the letter of \d, \w, \s, \h or \v, or of its upper case
 * complement, to the class number that regcomp.c uses for it. */
static int
S_nurex_shorthand_class(U8 letter)
{
    PERL_ARGS_ASSERT_NUREX_SHORTHAND_CLASS;

    int namedclass;
    switch (toLOWER_A(letter)) {
        case 'd': namedclass = ANYOF_DIGIT; break;
        case 'w': namedclass = ANYOF_WORDCHAR; break;
        case 's': namedclass = ANYOF_SPACE; break;
        case 'h': namedclass = ANYOF_HORIZWS; break;
        case 'v': namedclass = ANYOF_VERTWS; break;
        default: return OOB_NAMEDCLASS;
    }
    return namedclass + cBOOL(isUPPER_A(letter));
}

/* Add the node for a shorthand class. The instruction follows the
 * character set modifier in force, except where the modifier makes no
 * difference: \h and \v mean the same under every one, and \d has no
 * members between 128 and 255 for /d to disagree about. */
static void
S_nurex_save_posix(pTHX_ RExC_state_t *pRExC_state, const char *start,
                   const char *end, int namedclass)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_POSIX;

    const bool invert = namedclass % 2;
    const bool horizontal = (namedclass - invert == ANYOF_HORIZWS);
    const U8 cls = horizontal ? CC_BLANK_ : namedclass_to_classnum(namedclass);
    U8 op = MIN(POSIXD + get_regex_charset(RExC_flags), POSIXA);
    if (horizontal || cls == CC_VERTSPACE_)
        op = POSIXU;
    else if (op == POSIXD
             && (cls == CC_DIGIT_ || cls == CC_XDIGIT_ || cls == CC_ASCII_))
        op = POSIXU;
    if (op == POSIXD)
        RExC_seen_d_op = true;
    else if (op == POSIXL)
        RExC_contains_locale = true;
    if (invert)
        op += NPOSIXD - POSIXD;

    nurex_node *node = nurex_open(pRExC_state, NU_POSIX, start);
    NUREX_POSIX_ID(node) = cls;
    node->op = op;
    pRExC_state->nurex->features.shorthands++;
    RExC_parse_set((char *)end);
    nurex_close(pRExC_state);
}

/* Parse \d, \w, \s, \h, \v and their complements, and \R and \X.
 * Returns false for any other escape. */
static bool
S_nurex_parse_shorthand(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_SHORTHAND;

    const char * const start = RExC_parse;
    const U8 letter = UCHARAT(start + 1);
    const int namedclass = nurex_shorthand_class(letter);
    enum nurex_kind kind;
    if (namedclass != OOB_NAMEDCLASS) {
        lint_open_class(pRExC_state);
        nurex_save_posix(pRExC_state, start, start + 2, namedclass);
        return TRUE;
    }
    switch (letter) {
        case 'R': kind = NU_LINEBREAK; break;
        case 'X': kind = NU_GRAPHEME; break;
        default: return FALSE;
    }
    nurex_open(pRExC_state, kind, start);
    RExC_parse_inc_by(2);
    nurex_close(pRExC_state);
    return TRUE;
}

/* Parse the braces of \b{...} or \B{...} and return the kind of
 * boundary. These follow Unicode rules whatever the modifiers say, which
 * is worth a warning under /a and promotes a /d pattern. */
static bound_type
S_nurex_braced_boundary(pTHX_ RExC_state_t *pRExC_state, const char **end)
{
    const char * const start = RExC_parse;
    const char *name = start + 3;
    const char * const close = (const char *)memchr(name, '}', RExC_end - name);
    if (!close) {
        RExC_parse_inc_by(3);
        vFAIL2("Missing right brace on \\%c{}", start[1]);
    }

    const char *trimmed = close;
    while (name < close && isBLANK(*name))
        name++;
    while (trimmed > name && isBLANK(trimmed[-1]))
        trimmed--;
    const STRLEN length = trimmed - name;
    if (!length) {
        RExC_parse_set((char *)close + 1);
        vFAIL2("Empty \\%c{}", start[1]);
    }

    const bound_type type = S_braced_boundary_type(name, length);
    if (type == TRADITIONAL_BOUND) {
        RExC_parse_set((char *)trimmed);
        vFAIL2utf8f("'%" UTF8f "' is an unknown bound type",
                    UTF8fARG(UTF, length, name));
    }

    const regex_charset charset = get_regex_charset(RExC_flags);
    if (charset >= REGEX_ASCII_RESTRICTED_CHARSET)
        ckWARNreg_lintn(close + 1, RExC_lint,
                   "Using /u for '%.*s' instead of /%s",
                   (int)(close + 1 - start), start,
                   charset == REGEX_ASCII_RESTRICTED_CHARSET
                   ? ASCII_RESTRICT_PAT_MODS : ASCII_MORE_RESTRICT_PAT_MODS);
    if (SWITCHES_TO_UNI_RULES)
        nurex_note_unicode_promotion(pRExC_state);
    *end = close + 1;
    return type;
}

/* Parse an atom that tests the position and consumes nothing: ^, $ and
 * the escapes \A, \z, \Z, \G, \b, \B and \K. Returns false if the text
 * is not one of these. */
static bool
S_nurex_parse_position(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_POSITION;

    struct nurex_tree *tree = pRExC_state->nurex;
    const char * const start = RExC_parse;
    enum nurex_kind kind = NU_ANCHOR;
    bool absolute_start = FALSE;
    U8 op;
    bound_type boundary = TRADITIONAL_BOUND;
    const char *end = start + 1;

    switch (*start) {
        case '^':
            op = RExC_flags & RXf_PMf_MULTILINE ? MBOL : SBOL;
            break;
        case '$':
            op = RExC_flags & RXf_PMf_MULTILINE ? MEOL : SEOL;
            break;
        case '\\':
            if (end == RExC_end)
                return FALSE;
            end++;
            switch (start[1]) {
                case 'K':
                    for (U32 id = tree->current; id; id = tree->nodes[id]->parent) {
                        if (tree->nodes[id]->kind == NU_ASSERTION) {
                            RExC_parse_set((char *)end);
                            vFAIL("\\K not permitted in lookahead/lookbehind");
                        }
                    }
                    op = KEEPS;
                    /* As in regatom(), prevent in-place substitution when
                     * the match can start after the first consumed byte. */
                    RExC_seen |= REG_LOOKBEHIND_SEEN;
                    break;
                case 'G':
                    if (RExC_pm_flags & PMf_WILDCARD) {
                        RExC_parse_set((char *)end);
                        /* diag_listed_as: Use of %s is not allowed in Unicode
                           property wildcard subpatterns in regex; marked by <-- HERE in m/%s/ */
                        vFAIL("Use of '\\G' is not allowed in Unicode property"
                              " wildcard subpatterns");
                    }
                    op = GPOS;
                    RExC_seen |= REG_GPOS_SEEN;
                    break;
                case 'A':
                    op = RExC_pm_flags & PMf_WILDCARD ? MBOL : SBOL;
                    absolute_start = op == SBOL;
                    break;
                case 'z':
                    op = RExC_pm_flags & PMf_WILDCARD ? MEOL : EOS;
                    break;
                case 'Z':
                    op = RExC_pm_flags & PMf_WILDCARD ? MEOL : SEOL;
                    break;
                case 'b':
                case 'B':
                    kind = NU_BOUNDARY;
                    if (start[2] == '{') {
                        boundary = S_nurex_braced_boundary(aTHX_ pRExC_state, &end);
                        op = LOC ? BOUNDL : BOUNDU;
                    }
                    else {
                        op = MIN(BOUND + get_regex_charset(RExC_flags), BOUNDA);
                        if (op == BOUND)
                            RExC_seen_d_op = true;
                    }
                    if (op == BOUNDL)
                        RExC_contains_locale = true;
                    if (start[1] == 'B')
                        op += NBOUND - BOUND;
                    RExC_seen |= REG_LOOKBEHIND_SEEN;
                    break;
                default:
                    return FALSE;
            }
            break;
        default:
            return FALSE;
    }

    nurex_node *node = nurex_open(pRExC_state, kind, start);
    if (kind == NU_BOUNDARY)
        NUREX_BOUNDARY(node) = boundary;
    else
        NUREX_ABSOLUTE_START(node) = absolute_start;
    node->op = op;
    if (kind == NU_ANCHOR && (op == EOS || op == SEOL || op == MEOL))
        tree->features.end_tests = true;
    RExC_parse_set((char *)end);
    RExC_seen_zerolen++;
    nurex_close(pRExC_state);
    return TRUE;
}

/* Store a resolved class in the tree's class table and add the NU_SET
 * node that refers to it. Returns the node's id. The table holds the
 * class by value, so the caller's copy can go out of scope, but the
 * SVs it points to must stay alive for as long as the compilation
 * uses them. */
static U32
S_nurex_save_set(pTHX_ RExC_state_t *pRExC_state, const char *start,
                 const resolved_regclass *resolved)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_SET;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (tree->set_count == tree->set_capacity) {
        const Size_t limit = MIN(U32_MAX, Size_t_MAX / sizeof(*tree->classes));
        if (tree->set_capacity > limit / 2)
            FAIL("Regexp out of space");
        const U32 capacity = tree->set_capacity ? 2 * tree->set_capacity : 4;
        Renew(tree->classes, capacity, resolved_regclass);
        tree->set_capacity = capacity;
    }
    const U32 id = tree->count;
    tree->classes[tree->set_count] = *resolved;
    if (resolved->runtime_defns)
        tree->features.late_sets = true;
    nurex_node *node = nurex_open(pRExC_state, NU_SET, start);
    NUREX_SET_ID(node) = tree->set_count++;
    nurex_close(pRExC_state);
    return id;
}

/* What decides how a pattern under these flags folds: one character to one
 * or to several, and whether /aa keeps ASCII letters apart. */
static U32
S_nurex_folding_rules(U32 flags)
{
    PERL_ARGS_ASSERT_NUREX_FOLDING_RULES;

    const U32 fold = flags & (RXf_PMf_FOLD|RXf_PMf_FOLD_FULL);
    return !(fold & RXf_PMf_FOLD) ? 0
         : get_regex_charset(flags) == REGEX_ASCII_MORE_RESTRICTED_CHARSET
           ? fold | RXf_PMf_CHARSET : fold;
}

/* Read a (?[ ]) that reached the pattern through an interpolated qr//,
 * as an operand of an enclosing (?[ ]). The text arrives wrapped in the
 * modifiers of that qr//, as in (?^:(?[ ... ])), and the wrappers can
 * nest. handle_regex_sets() calls this with RExC_parse at the outer
 * parenthesis. On return it is at the wrapper's closing parenthesis,
 * the enclosing flags are restored, and the caller owns the set.
 * 'set_flags' are the modifiers of the enclosing (?[ ]). */
static SV *
S_nurex_interpolated_set(pTHX_ RExC_state_t *pRExC_state, const U32 set_flags,
                         I32 *flagp, U32 depth)
{
    PERL_ARGS_ASSERT_NUREX_INTERPOLATED_SET;

    const U32 enclosing_flags = RExC_flags;
    SV * const limit = get_sv(RE_COMPILE_RECURSION_LIMIT, 0);
    if (limit && depth + 4 > 4 * (UV)SvIV(limit))
        vFAIL("Too many nested open parens");

    RExC_parse_inc_by(2);
    parse_lparen_question_flags(pRExC_state);
    if (*RExC_parse != ':')
        vFAIL("Expecting interpolated extended charclass");
    nurex_check_fold_classes_locale(pRExC_state);
    RExC_parse_inc_by(1);
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);

    SV *set = NULL;
    const STRLEN remaining = RExC_end - RExC_parse;
    if (memBEGINs(RExC_parse, remaining, "(?[")) {
        RExC_parse_inc_by(3);

        /* The operands are sets of folded words in a (*fold_classes:...),
         * and those of different folds do not compare. */
        if (RExC_i_is_simple && RExC_in_fold_classes
            && nurex_folding_rules(set_flags) != nurex_folding_rules(RExC_flags))
        {
            vFAIL("Nested (?[...]) with other folding rules is not allowed in"
                  " (*fold_classes:...)");
        }
        handle_regex_sets(pRExC_state, &set, flagp, depth + 4);
        RETURN_FAIL_ON_RESTART_FLAGP(flagp);
        RExC_parse_inc_by(2); /* ]) */
    }
    else if (memBEGINs(RExC_parse, remaining, "(?")) {
        set = nurex_interpolated_set(pRExC_state, set_flags, flagp, depth + 4);
        RETURN_FAIL_ON_RESTART_FLAGP(flagp);
        RExC_parse_inc_by(1); /* Nested modifier wrapper. */
    }

    if (!set)
        vFAIL("Expecting interpolated extended charclass");
    ENTER;
    SAVEFREESV(set);
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
    if (*RExC_parse != ')')
        vFAIL("Expecting interpolated extended charclass");
    RExC_flags = enclosing_flags | (RExC_flags & RXf_PMf_KEEPCOPY);
    if (DEPENDS_SEMANTICS && toUSE_UNI_CHARSET_NOT_DEPENDS)
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
    SvREFCNT_inc_simple_void_NN(set);
    LEAVE;
    return set;
}

/* A set of explicit characters with one simple fold can use a folded
 * literal. Keep /d byte matching and /l runtime folds tied to their source
 * characters when their equivalence is unknown. */
static bool
S_nurex_class_literal(pTHX_ RExC_state_t *pRExC_state, SV *set, UV *value)
{
    PERL_ARGS_ASSERT_NUREX_CLASS_LITERAL;

    const UV len = invlist_len_(set);
    if (!len || len % 2 || len > 2 * (MAX_FOLD_FROMS + 1))
        return false;
    const UV *bounds = invlist_array(set);
    *value = bounds[0];
    if (len == 2 && bounds[1] - bounds[0] == 1) {
        /* Let the resolved class decide whether /aa excludes the fold. */
        return FOLD_SIMPLE || !(ASCII_FOLD_RESTRICTED && *value > U8_MAX
                 && invlist_contains_cp_(PL_HasMultiCharFold, *value));
    }
    if (LOC)
        return false;

    const U32 flags = (FOLD_SIMPLE ? 0 : FOLD_FLAGS_FULL)
                    | (ASCII_FOLD_RESTRICTED ? FOLD_FLAGS_NOMIX_ASCII : 0);
    UV common = 0;
    for (UV i = 0; i < len; i += 2) {
        if (bounds[i + 1] - bounds[i] > MAX_FOLD_FROMS + 1)
            return false;
        for (UV cp = bounds[i]; cp < bounds[i + 1]; cp++) {
            if (DEPENDS_SEMANTICS && !isASCII(cp))
                return false;
            U8 text[UTF8_MAXBYTES_CASE + 1];
            STRLEN bytes;
            const UV folded = to_uni_fold_flags_(cp, text, &bytes, flags);
            if (bytes != UTF8SKIP(text) || (cp != *value && folded != common))
                return false;
            common = folded;
        }
    }
    return true;
}

/* Ask the shared compiler whether a class is equivalent to a single
 * literal character, and return the literal's opcode with the character
 * in *value, or END when it is not. A class the shared code cannot
 * judge from its code points alone, such as an inverted one or one
 * with a POSIX class under /l, is never a literal. As ANYOFL_FOLD says,
 * a class under /l can only depend on the locale through its folds. */
static U8
S_nurex_select_exact_set(pTHX_ RExC_state_t *pRExC_state,
                         const resolved_regclass *resolved, UV *value)
{
    PERL_ARGS_ASSERT_NUREX_SELECT_EXACT_SET;

    if (FOLD_SIMPLE || resolved->invert || resolved->posixl
        || resolved->runtime_defns || resolved->locale_properties
        || !resolved->codepoints
        || (!resolved->depends && (resolved->flags & ANYOF_WARN_SUPER__shared)))
        return END;

    const U32 dependency = resolved->depends ? HAS_D_RUNTIME_DEPENDENCY
                         : (resolved->flags & ANYOFL_FOLD)
                           ? HAS_L_RUNTIME_DEPENDENCY : 0;
    const U8 op = select_exact_regclass(pRExC_state,
        resolved->codepoints, resolved->utf8_only, dependency,
        resolved->computed, value);

    if (CLASS_IS_ALTERNATION && ASCII_FOLD_RESTRICTED) {
        /* The shared selector can combine ASCII s and long s as /u text.
         * The two letters are separate alternatives here. */
        if (op == EXACTFU)
            return END;
        /* A wide letter left after taking out the longer words still
         * reads a fold point. Long s, for example, gets EXACT_REQ8 because
         * it has no case partner in this table. */
        if (op == EXACTFU_REQ8
            || (op == EXACT_REQ8 && resolved->letters
                && invlist_contains_cp_(resolved->letters, *value)
                && nurex_letter_thirds(*value, true) == 1))
            return EXACTFAA;
    }

    /* Preserve a lone "s" under /di as an ordinary /d literal until
     * literal joining has decided whether it can form a full fold. */
    if (op == EXACTFU_S_EDGE)
        return EXACTF;

    /* The tree does not say that a literal needs a UTF-8 subject. That is
     * found again when it is emitted, and until then [\x{308}] is the same
     * literal as \x{308}. */
    return op == EXACT_REQ8 ? EXACT : op == EXACTFU_REQ8 ? EXACTFU : op;
}

/* In (*fold_classes:...) a class tests one letter of a fold. The least length
 * of a lookbehind takes that for a third of a character, unless the class is
 * made of written characters and ranges, which are looked at one by one. */
#define CLASS_TAKES_THIRD                                                   \
    (RExC_set_has_name || RExC_set_has_tilde || pRExC_state->set_has_bang)

/* Add a class to the tree, as a literal when a single literal can
 * express it under the current rules, and as a set otherwise. [a] is
 * one, and so is [Aa] under /i, but a character above 255 is not
 * under 'use bytes'. The literal form matters later, because a
 * literal can join its neighbours. A class for which 'is_letter' is
 * false must not do that under /i, where a character could then match
 * it and a neighbour together. The node records the flags in
 * force so that a later pass can tell which rules the class was read
 * under. */
static void
S_nurex_save_class_set(pTHX_ RExC_state_t *pRExC_state, const char *start,
                       const resolved_regclass *resolved, bool is_letter)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_CLASS_SET;

    /* Refused without /i too, so that adding a modifier to a pattern
     * does not make it an error. */
    if (RExC_in_fold_classes && resolved->runtime_defns)
        FAIL("A property resolved at match time is not allowed in (*fold_classes:...)");

    const U32 id = nurex_save_set(pRExC_state, start, resolved);
    struct nurex_tree *tree = pRExC_state->nurex;
    nurex_node *node = tree->nodes[id];
    NUREX_TEXT(node).class_flags = RExC_flags;
    if (node->full_fold && ASCII_FOLD_RESTRICTED)
        node->fold_charset = REGEX_ASCII_MORE_RESTRICTED_CHARSET;
    node->literal_form = NU_LITERAL_CLASS;
    node->written_class = !is_letter;
    node->fold_third = node->fold_classes && CLASS_TAKES_THIRD;
    node->fold_part = node->fold_classes
                   || (node->full_fold && is_letter && !resolved->computed);
    if (is_letter && CLASS_IS_ALTERNATION && resolved->letters) {
        node->open_class = true;
        tree->features.fold_classes = true;
        /* A letter of a fold becomes text if something beside the class can
         * have the rest of that fold. */
        if (!UTF && invlist_highest(resolved->letters) > U8_MAX) {
            tree->need_utf8 = true;
            nurex_note_unicode_promotion(pRExC_state);
        }
    }

    /* A resolved extended set has only its single-letter members in
     * this scope, even when its result is a single code point. */
    if (!is_letter && node->fold_classes && !LOC)
        return;

    UV value;
    const U8 op = nurex_select_exact_set(pRExC_state, resolved, &value);
    if (op == END || (IN_BYTES && value > U8_MAX)
        || (!is_letter && isEXACTFish(op)))
        return;

    /* A wide character computed by a class or property can stay in its
     * set without changing the meaning of /d elsewhere. */
    if (value > U8_MAX && !UTF && !RExC_uni_semantics)
        return;

    node->kind = NU_LITERAL;
    NUREX_TEXT(node).codepoint = value;
    node->op = op;
    tree->has_literal_points = true;
    if (!UTF && value > U8_MAX) {
        tree->need_utf8 = true;
        nurex_note_unicode_promotion(pRExC_state);
    }
}

/* Add a class node for the code points that a (?[ ]), or one character of
 * a sequence in it, comes to. This takes over the caller's reference.
 * Under /l the list can only be interpreted at run time, so it is always
 * kept as a set. */
static void
S_nurex_save_regex_set_chars(pTHX_ RExC_state_t *pRExC_state,
                             const char *start, SV *codepoints)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_REGEX_SET_CHARS;

    resolved_regclass resolved = { 0 };
    resolved.codepoints = codepoints;
    SAVEFREESV(codepoints);
    if (LOC) {
        resolved.locale = true;
        resolved.flags = ANYOFL_UTF8_LOCALE_REQD;
        RExC_contains_locale = true;
        nurex_save_set(pRExC_state, start, &resolved);
        return;
    }
    /* A result of one character is a literal, which can join its
     * neighbours and be searched for. Under /i [s] is the letter s, but
     * (?[ [s] ]) matches one whole character as any other class does. */
    nurex_save_class_set(pRExC_state, start, &resolved, false);
}

/* Add a node that keeps the letters on either side of it apart. */
static void
S_nurex_save_fold_break(pTHX_ RExC_state_t *pRExC_state, const char *start)
{
    nurex_node *node = nurex_open(pRExC_state, NU_BOUNDARY, start);
    node->op = BOUNDU;
    NUREX_BOUNDARY(node) = NU_FOLD_BREAK;
    pRExC_state->nurex->features.fold_breaks = true;
    nurex_close(pRExC_state);
}

/* A derived word keeps its own spelling when its parent is a byte
 * pattern. Its letters must stay together under full folding. */
static bool
S_nurex_save_wide_word(pTHX_ RExC_state_t *pRExC_state, const char *start,
                       AV *sequence)
{
    if (!S_sequence_needs_own_encoding(aTHX_ pRExC_state, sequence))
        return false;
    SV *word = newSVpvs("");
    SAVEFREESV(word);
    SvUTF8_on(word);
    for (SSize_t j = 0; j <= AvFILLp(sequence); j++) {
        U8 bytes[UTF8_MAXBYTES + 1];
        U8 *end = uvchr_to_utf8(bytes, SvUV(AvARRAY(sequence)[j]));
        sv_catpvn(word, (char *)bytes, end - bytes);
    }
    nurex_node *node = nurex_open(pRExC_state, NU_WIDE_SEQUENCE, start);
    NUREX_WIDE_SEQUENCE(node).text = word;
    NUREX_WIDE_SEQUENCE(node).flags = S_wide_sequence_flags(pRExC_state);
    nurex_close(pRExC_state);
    return true;
}

/* Whether all sequences in a (?[ ]) are under /ii, with the same rules */
#define SET_TEXTS_ARE_FULL                                                  \
    (RExC_set_texts == SET_TEXTS_FULL || RExC_set_texts == SET_TEXTS_FULL_AA)

/* Whether a position of a text in a (?[ ]) is a letter that, in the sequence
 * as written, can take a third of a character. The texts of a sequence under
 * /ii are written out, but a lookbehind goes by the least length of the
 * sequence itself. */
static bool
S_set_text_takes_third(pTHX_ RExC_state_t *pRExC_state, SV *chars)
{
    if (!SET_TEXTS_ARE_FULL)
        return false;

    const bool aa = RExC_set_texts == SET_TEXTS_FULL_AA;
    const UV cp = invlist_lowest(chars);
    U8 folded[UTF8_MAXBYTES_CASE + 1];
    STRLEN bytes;
    if (UNICODE_IS_SURROGATE(cp) || UNICODE_IS_SUPER(cp))
        return false;
    const UV letter = to_uni_fold_flags_(cp, folded, &bytes, FOLD_FLAGS_FULL
                                         | (aa ? FOLD_FLAGS_NOMIX_ASCII : 0));
    /* One that stands for several letters is also there letter by letter */
    return bytes == UVCHR_SKIP(letter) && nurex_letter_thirds(letter, aa) == 1;
}

/* Add an arm for each sequence from a (?[ ]), in the order that they have. Each
 * position matches a whole character, unless the set has words. A folded word
 * is saved as its letters, which can match parts of one fold, under the
 * modifiers where it is written. No fold goes over the edges of that. */
static void
S_nurex_save_set_sequences(pTHX_ RExC_state_t *pRExC_state, const char *start,
                           AV *sequences)
{
    struct nurex_tree *tree = pRExC_state->nurex;
    for (SSize_t i = 0; i <= AvFILLp(sequences); i++) {
        AV *sequence = MUTABLE_AV(AvARRAY(sequences)[i]);
        const bool is_word = S_is_folded_word(aTHX_ sequence);
        const U32 set_flags = RExC_flags;
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        if (is_word) {
            const Size_t length = S_sequence_length(aTHX_ sequence);
            AV *letters = newAV_mortal();
            for (Size_t j = 0; j < length; j++)
                av_push_simple(letters, SvREFCNT_inc_NN(AvARRAY(sequence)[j]));
            RExC_flags = (U32)SvUV(AvARRAY(sequence)[length + WORD_FLAGS]);
            sequence = letters;
            S_nurex_save_fold_break(aTHX_ pRExC_state, start);
        }
        for (SSize_t j = 0; j <= AvFILLp(sequence); j++) {
            UV letter;
            if (   (is_word || SET_HAS_WORDS)
                && fold_set_letter(pRExC_state, AvARRAY(sequence)[j], &letter))
            {
                if (!UTF && !RExC_uni_semantics) {
                    AV *word = S_fold_set_word(aTHX_ pRExC_state, sequence, &j, letter);
                    if (S_nurex_save_wide_word(aTHX_ pRExC_state, start, word))
                        continue;
                    for (SSize_t k = 0; k <= AvFILLp(word); k++)
                        nurex_save_folded_codepoint(pRExC_state, start, RExC_parse,
                                                   SvUV(AvARRAY(word)[k]));
                }
                else
                    nurex_save_folded_codepoint(pRExC_state, start, RExC_parse, letter);
            }
            else {
                /* The list is changed, and other sequences and tests can
                 * have the same one */
                const U32 id = tree->count;
                nurex_save_regex_set_chars(pRExC_state, start,
                                invlist_clone(AvARRAY(sequence)[j], NULL));
                tree->nodes[id]->fold_third = S_set_text_takes_third(aTHX_
                                        pRExC_state, AvARRAY(sequence)[j]);
                tree->nodes[id]->fold_part = SET_TEXTS_ARE_FULL;
            }
        }
        if (is_word) {
            S_nurex_save_fold_break(aTHX_ pRExC_state, start);
            RExC_flags = set_flags;
        }
        nurex_close(pRExC_state);
    }
}

/* Add the arms of a lookahead that matches where some text of two or more
 * characters is none of 'sequences', which have the longest first. A text of a
 * length that none of them has is one, so there is no need to go on to longer
 * ones. */
static void
S_nurex_save_other_texts(pTHX_ RExC_state_t *pRExC_state, const char *start,
                         AV *sequences)
{
    SSize_t last = AvFILLp(sequences);
    bool found = true;

    /* The texts of a folded word have several lengths */
    if (S_has_folded_word(aTHX_ sequences))
        vFAIL("Too many combinations of sequences in (?[...])");

    for (SSize_t length = 2; found; length++) {
        AV *same_length = newAV_mortal();
        while (last >= 0
               && av_count(MUTABLE_AV(AvARRAY(sequences)[last])) == (Size_t)length)
            av_push_simple(same_length, SvREFCNT_inc_NN(AvARRAY(sequences)[last--]));
        found = av_count(same_length) > 0;

        nurex_open(pRExC_state, NU_SEQUENCE, start);
        if (found) {
            nurex_node *look = nurex_open(pRExC_state, NU_ASSERTION, start);
            NUREX_ASSERTION(look) = NU_NEGATIVE_LOOKAHEAD;
            RExC_seen_zerolen++;
            S_nurex_save_set_sequences(aTHX_ pRExC_state, start, same_length);
            nurex_close(pRExC_state);
        }
        for (SSize_t i = 0; i < length; i++)
            nurex_save_any_character(pRExC_state, start);
        nurex_close(pRExC_state);
    }
}

/* Add a lookahead for a test that 'chars' have in a (?[ ]). A sequence that
 * starts with none of them can be left out. */
static void
S_nurex_save_set_test(pTHX_ RExC_state_t *pRExC_state, const char *start,
                      AV *test, SV *chars)
{
    AV * const sequences = S_longest_first(aTHX_
                        MUTABLE_AV(AvARRAY(test)[TEST_SEQUENCES]), chars);
    nurex_node *look = nurex_open(pRExC_state, NU_ASSERTION, start);
    NUREX_ASSERTION(look) = S_test_matches(aTHX_ test) ? NU_POSITIVE_LOOKAHEAD
                                                      : NU_NEGATIVE_LOOKAHEAD;
    RExC_seen_zerolen++;
    if (S_test_is_endless(aTHX_ test))
        S_nurex_save_other_texts(aTHX_ pRExC_state, start, sequences);
    else
        S_nurex_save_set_sequences(aTHX_ pRExC_state, start, sequences);
    nurex_close(pRExC_state);
}

/* Add the result of a (?[ ]) that is more than a set of characters, in the
 * form that enum regex_set_part describes. It is a choice: one arm per
 * sequence, longest first as they come, then one for the single characters,
 * and one for those of each term, which looks ahead first. */
static void
S_nurex_save_regex_set_choices(pTHX_ RExC_state_t *pRExC_state,
                               const char *start, SV *set)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_REGEX_SET_CHOICES;

    AV *sequences;
    bool negated;
    SV * const chars = regex_set_parts(set, &sequences, &negated);
    AV * const guarded = S_regex_set_guarded(aTHX_ set);
    struct nurex_tree *tree = pRExC_state->nurex;
    const U32 id = tree->count;

    assert(!negated);
    nurex_open(pRExC_state, NU_CHOICE, start);
    S_nurex_save_set_sequences(aTHX_ pRExC_state, start, sequences);
    if (invlist_len_(chars)) {
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        nurex_save_regex_set_chars(pRExC_state, start, SvREFCNT_inc_NN(chars));
        nurex_close(pRExC_state);
    }
    else if (S_regex_set_singles(aTHX_ set) != SINGLES_NONE) {
        if (SET_HAS_WORDS && CLASS_TAKES_THIRD)
            tree->nodes[id]->fold_third = true;
        else {
            tree->nodes[id]->empty_test = true;
            tree->features.empty_test = true;
        }
    }
    /* Every operator on words gives a set without tests */
    assert(!guarded || !SET_HAS_WORDS);
    for (SSize_t i = 0; guarded && i <= AvFILLp(guarded); i++) {
        SV **term = AvARRAY(MUTABLE_AV(AvARRAY(guarded)[i]));
        AV * const tests = MUTABLE_AV(term[TERM_TESTS]);
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        for (SSize_t j = 0; j <= AvFILLp(tests); j++)
            S_nurex_save_set_test(aTHX_ pRExC_state, start,
                                  MUTABLE_AV(AvARRAY(tests)[j]),
                                  term[TERM_CHARS]);
        nurex_save_regex_set_chars(pRExC_state, start,
                                   SvREFCNT_inc_NN(term[TERM_CHARS]));
        nurex_close(pRExC_state);
    }
    nurex_close(pRExC_state);
    tree->nodes[id]->written_class = true;
}

/* Refuse the result of a (?[ ]) with a '~' in it if it can't be matched,
 * with RExC_parse just past the end of the expression. The operator leaves
 * every longer member that its operand does not have. An operand may be such
 * a set, but no choice can list all of its members. */
static void
S_nurex_check_regex_set_complement(pTHX_ RExC_state_t *pRExC_state, SV *set)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_REGEX_SET_COMPLEMENT;

    AV *sequences;
    bool negated;

    PERL_UNUSED_RESULT(regex_set_parts(set, &sequences, &negated));
    if (negated)
        vFAIL("'~' leaves infinitely many members in (?[...])");
}

/* Read (?[ ... ]), with RExC_parse just past the "(?[". The shared
 * code evaluates the set expression to a list of code points, which
 * becomes one class node, or to one with sequences. The set is always read
 * under Unicode rules. What follows it goes back to /d or /l, though /d
 * stays /u if something in the set, such as \p{}, asked for that. */
static void
S_nurex_parse_regex_set(pTHX_ RExC_state_t *pRExC_state, const char *start,
                        U32 depth)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_REGEX_SET;

    SV *set = NULL;
    I32 flags = 0;
    const bool locale = LOC;
    const bool depends = DEPENDS_SEMANTICS;
    RExC_set_in_locale = locale;
    pRExC_state->set_has_bang = false;
    RExC_set_has_tilde = false;
    RExC_set_has_name = false;
    handle_regex_sets(pRExC_state, &set, &flags, depth);
    /* A syntax error croaks. Otherwise the set is always returned. */
    if (!set)
        FAIL("panic: regex set returned no code points");
    RExC_parse_inc_by(2); /* ]) */
    if (RExC_set_has_tilde) {
        ENTER;
        SAVEFREESV(set);
        nurex_check_regex_set_complement(pRExC_state, set);
        SvREFCNT_inc_simple_void_NN(set);
        LEAVE;
    }
    set = finish_regex_set(set);
    RExC_set_texts = regex_set_texts(set);
    lint_set(pRExC_state, set);
    if (locale)
        set_regex_charset(&RExC_flags, REGEX_LOCALE_CHARSET);

    if (is_invlist(set))
        nurex_save_regex_set_chars(pRExC_state, start, set);
    else {
        SAVEFREESV(set);
        nurex_save_regex_set_choices(pRExC_state, start, set);
    }
    if (depends && !toUSE_UNI_CHARSET_NOT_DEPENDS)
        set_regex_charset(&RExC_flags, REGEX_DEPENDS_CHARSET);
}

/* Add a sequence of code points from a class as an arm of the choice or
 * assertion being built. */
static void
S_nurex_save_class_sequence(pTHX_ RExC_state_t *pRExC_state,
                            const char *start, AV *sequence)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_CLASS_SEQUENCE;

    const char *end = RExC_parse;
    nurex_open(pRExC_state, NU_SEQUENCE, start);
    if (S_nurex_save_wide_word(aTHX_ pRExC_state, start, sequence)) {
        nurex_close(pRExC_state);
        return;
    }
    for (SSize_t i = 0; i <= AvFILLp(sequence); i++) {
        const UV cp = SvUV(AvARRAY(sequence)[i]);
        if (FOLD)
            nurex_save_folded_codepoint(pRExC_state, start, end, cp);
        else {
            /* As for a lone wide escape: the word needs a
             * UTF-8 pattern to be stored as text. */
            if (cp > U8_MAX) {
                if (!UTF && !LOC && !UNICODE_IS_PERL_EXTENDED(cp))
                    pRExC_state->nurex->need_utf8 = true;
                nurex_note_unicode_promotion(pRExC_state);
            }
            nurex_save_codepoint(pRExC_state, start, end, cp);
        }
    }
    nurex_close(pRExC_state);
}

/* Add a class for the single characters in 'complement', an array indexed by
 * enum class_complement, or with 'negated' for all others. */
static void
S_nurex_save_complement_chars(pTHX_ RExC_state_t *pRExC_state,
                              const char *start, AV *complement, bool negated)
{
    SV **parts = AvARRAY(complement);
    resolved_regclass chars = { .computed = true };

    if (AvFILLp(complement) >= COMPLEMENT_UTF8_LOCALE) {
        /* The matcher folds these and then takes the complement, as it does
         * for a \P{} without a sequence. */
        AV *properties = newAV_mortal();
        av_fill(properties, LOCALE_UNFOLDED);
        av_push_simple(properties, SvREFCNT_inc_NN(parts[COMPLEMENT_CHARS]));
        av_push_simple(properties,
                       SvREFCNT_inc_NN(parts[COMPLEMENT_UTF8_LOCALE]));
        chars.locale_properties = properties;
        chars.locale = true;
        chars.flags = ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
        chars.invert = !negated;
        RExC_contains_locale = true;
        nurex_save_set(pRExC_state, start, &chars);
        return;
    }
    chars.codepoints = invlist_clone(parts[COMPLEMENT_CHARS], NULL);
    SAVEFREESV(chars.codepoints);
    if (negated)
        invlist_invert_(chars.codepoints);
    nurex_save_class_set(pRExC_state, start, &chars, false);
}

/* Add a positive lookahead for what a \P{} is the complement of, held as an
 * array indexed by enum class_complement. An inverted class with that \P{}
 * matches nowhere else. */
static void
S_nurex_save_class_requirement(pTHX_ RExC_state_t *pRExC_state,
                               const char *start, AV *complement)
{
    SV **parts = AvARRAY(complement);
    AV *sequences = MUTABLE_AV(parts[COMPLEMENT_SEQUENCES]);

    nurex_node *look = nurex_open(pRExC_state, NU_ASSERTION, start);
    NUREX_ASSERTION(look) = NU_POSITIVE_LOOKAHEAD;
    RExC_seen_zerolen++;
    for (SSize_t i = 0; i <= AvFILLp(sequences); i++)
        nurex_save_class_sequence(pRExC_state, start,
                                  MUTABLE_AV(AvARRAY(sequences)[i]));
    if (SvOK(parts[COMPLEMENT_CHARS])) {
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        S_nurex_save_complement_chars(aTHX_ pRExC_state, start, complement,
                                      false);
        nurex_close(pRExC_state);
    }
    nurex_close(pRExC_state);
}

/* Add a negative lookahead that fails where one of the sequences
 * matches. The class after it still takes a single character. */
static void
S_nurex_save_class_exclusion(pTHX_ RExC_state_t *pRExC_state,
                             const char *start, AV *sequences)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_CLASS_EXCLUSION;

    nurex_node *look = nurex_open(pRExC_state, NU_ASSERTION, start);
    NUREX_ASSERTION(look) = NU_NEGATIVE_LOOKAHEAD;
    RExC_seen_zerolen++;
    for (SSize_t i = 0; i <= AvFILLp(sequences); i++)
        nurex_save_class_sequence(pRExC_state, start,
                                  MUTABLE_AV(AvARRAY(sequences)[i]));
    nurex_close(pRExC_state);
}

/* Add a node that matches any one character. */
static void
S_nurex_save_any_character(pTHX_ RExC_state_t *pRExC_state, const char *start)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_ANY_CHARACTER;

    nurex_open(pRExC_state, NU_CLASS, start)->op = SANY;
    pRExC_state->nurex->features.dots++;
    nurex_close(pRExC_state);
}

/* Add a class that is more than a set of characters. A member can have
 * a multi-character fold or be a named sequence, and then the class is a
 * choice: one arm per multi-character string, longest first, then one
 * arm for the single characters. The \P{} of a sequence is an arm too,
 * for one character where the sequence does not match. An inverted class
 * with either has one arm, which looks ahead for them first. */
static void
S_nurex_save_class_choices(pTHX_ RExC_state_t *pRExC_state, const char *start,
                            const resolved_regclass *resolved)
{
    PERL_ARGS_ASSERT_NUREX_SAVE_CLASS_CHOICES;

    const char *end = RExC_parse;
    AV *matches = resolved->multi_matches;
    AV *complements = resolved->complements;
    nurex_node *choice = nurex_open(pRExC_state, NU_CHOICE, start);
    choice->fold_third = choice->fold_classes && !resolved->has_single_chars
                      && RExC_set_has_char && CLASS_TAKES_THIRD;

    /* An empty name outside brackets is an empty atom. */
    if (matches && AvFILLp(matches) < 0) {
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        nurex_close(pRExC_state);
    }

    /* Match longer sequences first, reversing source order at equal lengths
     * as the shared compiler does. The one-character arm comes last. */
    for (SSize_t len = matches ? AvFILLp(matches) : 0; len > 1; len--) {
        SV **bucket = av_fetch_simple(matches, len, false);
        if (!bucket)
            continue;
        AV *values = MUTABLE_AV(*bucket);
        HV *seen = NULL;
        for (SSize_t i = AvFILLp(values); i >= 0; i--) {
            SV *entry = AvARRAY(values)[i];
            if (SvROK(entry)) {
                nurex_open(pRExC_state, NU_SEQUENCE, start);
                S_nurex_save_fold_break(aTHX_ pRExC_state, start);
                nurex_save_class_sequence(pRExC_state, start, MUTABLE_AV(SvRV(entry)));
                S_nurex_save_fold_break(aTHX_ pRExC_state, start);
                nurex_close(pRExC_state);
                continue;
            }
            if (SvTYPE(entry) == SVt_PVAV) {
                nurex_save_class_sequence(pRExC_state, start, MUTABLE_AV(entry));
                continue;
            }
            nurex_node *arm = nurex_open(pRExC_state, NU_SEQUENCE, start);
            if (i > 0 || seen) {
                U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
                STRLEN foldlen;
                SV *place;
                (void) to_uni_fold_flags_(SvUV(entry), foldbuf, &foldlen,
                                          FOLD_FLAGS_FULL | (ASCII_FOLD_RESTRICTED
                                                          ? FOLD_FLAGS_NOMIX_ASCII : 0));
                arm->class_copy = class_repeats(&seen,
                    long_fold_key(pRExC_state, SvUV(entry), foldbuf, foldlen), &place);
                pRExC_state->nurex->features.class_copies |= arm->class_copy;
            }
            nurex_save_folded_codepoint(pRExC_state, start, end, SvUV(entry));
            nurex_close(pRExC_state);
        }
    }

    for (SSize_t i = 0; complements && i <= AvFILLp(complements); i++) {
        AV *complement = MUTABLE_AV(AvARRAY(complements)[i]);
        SV **parts = AvARRAY(complement);
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        nurex_save_class_exclusion(pRExC_state, start,
                                   MUTABLE_AV(parts[COMPLEMENT_SEQUENCES]));
        if (SvOK(parts[COMPLEMENT_CHARS]))
            S_nurex_save_complement_chars(aTHX_ pRExC_state, start, complement,
                                          true);
        else
            nurex_save_any_character(pRExC_state, start);
        nurex_close(pRExC_state);
    }

    if (resolved->has_single_chars || resolved->excluded || resolved->required) {
        AV *required = resolved->required;
        nurex_open(pRExC_state, NU_SEQUENCE, start);
        if (resolved->excluded)
            nurex_save_class_exclusion(pRExC_state, start, resolved->excluded);
        for (SSize_t i = 0; required && i <= AvFILLp(required); i++)
            S_nurex_save_class_requirement(aTHX_ pRExC_state, start,
                                           MUTABLE_AV(AvARRAY(required)[i]));
        if (resolved->has_single_chars && RExC_in_fold_classes
            && FOLD && !FOLD_SIMPLE && !LOC)
        {
            /* The other arms already hold the explicit folded words. */
            resolved_regclass single = *resolved;
            single.multi_matches = NULL;
            if (single.letters) {
                SV * const longer = ASCII_FOLD_RESTRICTED
                    ? longer_folds(pRExC_state, resolved->letters)
                    : PL_HasMultiCharFold;
                single.letters = NULL;
                invlist_subtract_(resolved->letters, longer, &single.letters);
                SAVEFREESV(single.letters);
            }
            nurex_save_class_set(pRExC_state, start, &single, true);
        }
        else if (resolved->has_single_chars)
            nurex_save_class_set(pRExC_state, start, resolved, true);
        else
            nurex_save_any_character(pRExC_state, start);
        nurex_close(pRExC_state);
    }
    nurex_close(pRExC_state);
}

/* A repeated spelling of the same character still forms a singleton.
 * A named sequence is a separate alternative, even if its length is the
 * same as a character's fold. */
static SV *
S_nurex_single_fold_member(pTHX_ const resolved_regclass *resolved)
{
    AV *matches = resolved->multi_matches;
    if (!matches || resolved->has_single_chars)
        return NULL;

    SV *member = NULL;
    for (SSize_t len = AvFILLp(matches); len > 1; len--) {
        SV **bucket = av_fetch_simple(matches, len, false);
        if (!bucket)
            continue;
        AV *values = MUTABLE_AV(*bucket);
        for (SSize_t i = 0; i <= AvFILLp(values); i++) {
            SV *entry = AvARRAY(values)[i];
            if (SvROK(entry) || SvTYPE(entry) == SVt_PVAV
                || (member && SvUV(member) != SvUV(entry)))
                return NULL;
            member = entry;
        }
    }
    return member;
}

/* Read a bracketed class, or with stop_at_1 a single \p{}, \P{} or
 * \N{} outside brackets. The shared class parser resolves the text
 * and this function picks the node: a folded literal, a choice when
 * some member matches several characters, REG_ANY for a class of
 * everything but newline, and otherwise a literal or a set. */
static void
S_nurex_parse_class(pTHX_ RExC_state_t *pRExC_state, U32 depth, bool stop_at_1)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_CLASS;

    const char * const start = RExC_parse;
    I32 flags = 0;
    resolved_regclass resolved = { 0 };

    pRExC_state->set_has_bang = false;
    RExC_set_has_tilde = false;
    RExC_set_has_name = false;
    RExC_set_has_char = false;
    if (!stop_at_1)
        RExC_parse_inc_by(1);
    if (!S_regclass_internal(aTHX_ pRExC_state, &flags, depth, stop_at_1, true,
                             false, cBOOL(RExC_strict), false, NULL, &resolved))
        FAIL2("panic: regclass returned failure, flags=%#" UVxf, (UV)flags);

    if (resolved.codepoints)
        SAVEFREESV(resolved.codepoints);
    if (resolved.utf8_only)
        SAVEFREESV(resolved.utf8_only);
    if (resolved.locale_only)
        SAVEFREESV(resolved.locale_only);
    if (resolved.letters)
        SAVEFREESV(resolved.letters);
    if (!stop_at_1) {
        if (RExC_parse == RExC_end || *RExC_parse != ']') {
            RExC_parse_set((char *)start + 1);
            vFAIL("Unmatched [");
        }
        RExC_parse_inc_by(1);
    }

    struct nurex_tree *tree = pRExC_state->nurex;
    const U32 id = tree->count;
    /* A wide character in a written range can contribute a folded word
     * even if the class itself only needs an inversion list. Its word
     * needs the same encoding as an explicit wide folded character. */
    if (RExC_in_fold_classes && FOLD && !FOLD_SIMPLE && !UTF && !IN_BYTES && !LOC
        && !ASCII_FOLD_RESTRICTED && resolved.letters
        && invlist_highest(resolved.letters) > U8_MAX)
    {
        SV *words = NULL;
        invlist_intersection_(resolved.letters, PL_HasMultiCharFold, &words);
        const bool wide = invlist_len_(words) && invlist_highest(words) > U8_MAX;
        SvREFCNT_dec_NN(words);
        if (wide) {
            tree->need_utf8 = true;
            nurex_note_unicode_promotion(pRExC_state);
        }
    }
    if (resolved.folded_literal) {
        lint_characters(pRExC_state, &resolved.codepoint, 1);
        nurex_save_folded_codepoint(pRExC_state, start, RExC_parse,
                                    resolved.codepoint);
        /* [s] is the letter s, but [\xDF] stays a class, unless it is the
         * alternation of its one member. */
        tree->nodes[id]->written_class = !FOLD_SIMPLE && !stop_at_1
            && !CLASS_IS_ALTERNATION
            && invlist_contains_cp_(PL_HasMultiCharFold, resolved.codepoint);
        return;
    }
    if (resolved.excluded && CLASS_IS_ALTERNATION && RExC_in_fold_classes) {
        /* The class gives single letters here, as (?[ ! ... ]) does. None of
         * them is one of the sequences, so there is nothing to look for. */
        resolved.excluded = NULL;
        if (!resolved.has_single_chars) {
            resolved.codepoints = add_range_to_invlist_(NULL, 0, UV_MAX);
            SAVEFREESV(resolved.codepoints);
            resolved.has_single_chars = true;
            resolved.invert = false;
        }
    }
    if (resolved.multi_matches || resolved.excluded || resolved.complements
        || resolved.required)
    {
        /* A \P{} with sequences is an arm that matches a whole character. The
         * written members beside it are letters all the same. */
        const bool open = CLASS_IS_ALTERNATION && !resolved.excluded
                       && (resolved.multi_matches || resolved.complements);
        if (resolved.multi_matches && !resolved.excluded && !resolved.complements
            && (open || (!stop_at_1 && FOLD && !FOLD_SIMPLE
                         && ((RExC_flags & RXf_PMf_FOLD_FULL) || RExC_in_fold_classes))))
        {
            /* Beside a named set the class has a test for a single letter,
             * which counts for the least length even if it has no members */
            SV *member = RExC_in_fold_classes && RExC_set_has_char && CLASS_TAKES_THIRD
                       ? NULL : S_nurex_single_fold_member(aTHX_ &resolved);
            if (member) {
                const UV value = SvUV(member);
                lint_characters(pRExC_state, &value, 1);
                nurex_save_folded_codepoint(pRExC_state, start, RExC_parse,
                                            value);
                return;
            }
        }
        nurex_save_class_choices(pRExC_state, start, &resolved);
        tree->nodes[id]->open_class = open;
        tree->nodes[id]->written_class = !open && !stop_at_1;
        return;
    }

    if (resolved.non_newline) {
        lint_open_class(pRExC_state);
        nurex_open(pRExC_state, NU_CLASS, start)->op = REG_ANY;
        tree->features.dots++;
        nurex_close(pRExC_state);
    }
    else {
        nurex_save_class_set(pRExC_state, start, &resolved, true);
        const nurex_node *node = tree->nodes[id];
        if (resolved.letters && node->kind == NU_SET
            && nurex_fold_class_joins(node))
            tree->features.fold_classes = true;
    }
}

/* Parse one piece of a sequence and any quantifier that follows it.
 * The first character selects the reader. Most readers add exactly one
 * node. A reader that adds none, such as a flag change or a group
 * that turned out empty, leaves nothing for a quantifier to apply to.
 * Returns the bits described at nurex_parse_choice(), or TRYAGAIN for
 * a flag change. */
static I32
S_nurex_parse_atom(pTHX_ RExC_state_t *pRExC_state, U32 depth, UV limit,
                   const char *piece_start)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_ATOM;

    struct nurex_tree *tree = pRExC_state->nurex;
    const U32 id = tree->count;
    const char * const token = RExC_parse;
#ifdef DEBUGGING
    /* Only mark complete atoms. Leave the contents of classes and
     * Perl blocks to their own readers. A brace read here was literal
     * even if removing a comment would form a quantifier. */
    if (tree->spelling) {
        U8 *mark = tree->spelling + (token - RExC_start);
        if (*token == '{')
            *mark = NU_BRACE;
        else if (*token == '#' || is_PATWS_safe(token, RExC_end, UTF)
                 || (*token == '\\' && token + 1 < RExC_end
                     && (token[1] == ' ' || token[1] == '#')))
            *mark = RExC_flags & RXf_PMf_EXTENDED_MORE ? NU_QUOTE_XX : NU_QUOTE;
    }
#endif
    I32 flags = HASWIDTH;

    if (RExC_end - token >= 4 && memEQ(token, "(?P=", 4)) {
        RExC_parse_inc_by(4);
        nurex_parse_named_backref(pRExC_state, token, ')');
    }
    else if (*token == '(') {
        enum nurex_kind kind = NU_CAPTURE;
        if (RExC_flags & RXf_PMf_NOCAPTURE)
            kind = NU_CHOICE;
        flags = nurex_parse_choice(pRExC_state, kind, depth + 4, limit);
    }
    else if (nurex_parse_position(pRExC_state)) {
        const bool start = *token == '^'
                        || (*token == '\\' && token[1] == 'A');
        flags = start ? ONLY_START_ANCHOR : 0;
        if (*token == '^')
            flags |= NU_LONE_CARET;
    }
    else if (!UTF8_IS_INVARIANT(UCHARAT(token))
             || (*token == '\\' && token + 1 < RExC_end
                 && !UTF8_IS_INVARIANT(UCHARAT(token + 1))))
    {
        nurex_parse_codepoint(pRExC_state);
    }
    else if (*token == '\\') {
        if (token + 1 == RExC_end)
            FAIL("Trailing \\");
        if (!isALPHANUMERIC_A(UCHARAT(token + 1)))
            return nurex_parse_literal(pRExC_state);
        if (token[1] == 'p' || token[1] == 'P' || token[1] == 'N') {
            nurex_parse_class(pRExC_state, depth, true);

            /* The empty name is a choice with one empty alternative. */
            const nurex_node * const node = tree->nodes[id];
            if (   node->kind == NU_CHOICE
                && node->first_child == node->last_child
                && !node->first_child->first_child)
            {
                flags = NU_WRITTEN_EMPTY;
                lint_characters(pRExC_state, NULL, 0);
            }
        }
        else if (!nurex_parse_shorthand(pRExC_state)
                 && !nurex_parse_literal_escape(pRExC_state))
        {
            if (token[1] == 'C') {
                RExC_parse_inc_by(1);
                vFAIL("\\C no longer supported");
            }
            if (isALPHA_A(token[1]) && token[1] != 'k' && token[1] != 'g') {
                /* A brace that does not start a quantifier is an error */
                if (token[2] != '{'
                    || S_regcurly_extended(token + 2, RExC_end, NULL,
                                            true, cBOOL(UTF))) {
                    if (RExC_strict) {
                        RExC_parse_set((char *)token + 2);
                        vFAIL2("Unrecognized escape \\%.1s", token + 1);
                    }
                    ckWARN2reg(token + 2, "Unrecognized escape \\%.1s passed through",
                               token + 1);
                }
                return nurex_parse_literal(pRExC_state);
            }
            nurex_parse_backref(pRExC_state);
        }
    }
    else if (*token == '[') {
        nurex_parse_class(pRExC_state, depth, false);
        tree->nodes[id]->pending_fold_bracket = true;
    }
    else if (*token == '.') {
        const U8 dot = RExC_flags & RXf_PMf_SINGLELINE ? SANY : REG_ANY;
        lint_open_class(pRExC_state);
        nurex_open(pRExC_state, NU_CLASS, token)->op = dot;
        pRExC_state->nurex->features.dots++;
        RExC_parse_inc_by(1);
        nurex_close(pRExC_state);
    }
    else if (*token == '*' || *token == '+' || *token == '?') {
        RExC_parse_inc_by(1);
        vFAIL("Quantifier follows nothing");
    }
    else {
        return nurex_parse_literal(pRExC_state);
    }

    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
    return tree->count == id ? flags
         : nurex_parse_quantifier(pRExC_state, tree->nodes[id],
                                  flags, piece_start);
}

/* Read the test of (?(test)yes|no) when it is not an assertion or a
 * code block, which the caller handles. RExC_parse is just past the
 * second parenthesis. The forms are a capture number, <name> or
 * 'name', R for any recursion, R followed by a group number or by
 * &name for a particular one, and DEFINE. A name is returned in *name
 * with the offset of its end in *reference_end, for an error raised
 * once names are bound. A number is returned in *capture. */
static enum nurex_predicate
S_nurex_parse_condition(pTHX_ RExC_state_t *pRExC_state, SV **name,
                         U32 *capture, U32 *reference_end)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_CONDITION;

    const char open = *RExC_parse;
    enum nurex_predicate kind = NU_TEST_CAPTURE;
    if (open == '<' || open == '\'') {
        const char close = open == '<' ? '>' : '\'';
        RExC_parse_inc_by(1);
        char * const start = RExC_parse;
        *name = reg_scan_name(pRExC_state, REG_RSN_RETURN_NAME);
        *reference_end = RExC_parse - RExC_start;
        if (RExC_parse == start || *RExC_parse != close)
            vFAIL2("Sequence (?(%c... not terminated", open);
        RExC_parse_inc_by(1);
    }
    else if (memBEGINs(RExC_parse, (STRLEN)(RExC_end - RExC_parse), "DEFINE")) {
        kind = NU_DEFINE;
        RExC_parse_inc_by(sizeof("DEFINE") - 1);
    }
    else {
        const bool recursive = open == 'R';
        if (recursive) {
            kind = NU_TEST_RECURSION;
            RExC_parse_inc_by(1);
        }
        if (recursive && *RExC_parse == ')') {
            kind = NU_TEST_ANY_RECURSION;
        }
        else if (recursive && *RExC_parse == '&') {
            RExC_parse_inc_by(1);
            *name = reg_scan_name(pRExC_state, REG_RSN_RETURN_NAME);
            *reference_end = RExC_parse - RExC_start;
        }
        else if (recursive && *RExC_parse == '0') {
            RExC_parse_inc_by(1);
        }
        else if (!recursive && (open == '+' || open == '-')
                 && isDIGIT(RExC_parse[1])) {
            *capture = relative_condition(pRExC_state);
        }
        else if (inRANGE(*RExC_parse, '1', '9')) {
            const char *end;
            *capture = (U32)S_condition_group(RExC_parse, RExC_end, &end);
            RExC_parse_set((char *)end);
        }
        else {
            RExC_parse_inc_safe();
            vFAIL("Unknown switch condition (?(...))");
        }
    }
    if (*RExC_parse != ')') {
        RExC_parse_inc_safe();
        vFAIL("Switch condition not recognized");
    }
    RExC_parse_inc_by(1);
    return kind;
}

/* Read a subpattern call: (?R), (?0), (?1), (?+1), (?-1), (?&name) or
 * (?P>name). RExC_parse is just past the "(?". Returns false, having
 * consumed nothing, when what follows is not a call.
 *
 * A backward relative number is resolved here, to the group the
 * current arm defined. A forward one becomes a logical number, and
 * nurex_bind_references() finds its group once the whole pattern has
 * been read. */
static bool
S_nurex_parse_call(pTHX_ RExC_state_t *pRExC_state, const char *start)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_CALL;

    const char prefix = *RExC_parse;
    enum nurex_numbering numbering = NU_ABSOLUTE;
    I32 number = 0;
    SV *name = NULL;

    if (prefix == 'R' || prefix == '0') {
        RExC_parse_inc_by(1);
        if (prefix == '0' && RExC_parse < RExC_end && isDIGIT(*RExC_parse))
            vFAIL("Illegal pattern");
        if (*RExC_parse != ')')
            FAIL("Sequence (?R) not terminated");
    }
    else if (prefix == '&' || (prefix == 'P' && RExC_parse[1] == '>')) {
        RExC_parse_inc_by(prefix == '&' ? 1 : 2);
        char * const name_start = RExC_parse;
        name = reg_scan_name(pRExC_state, REG_RSN_RETURN_NAME);
        if (RExC_parse == name_start || *RExC_parse != ')')
            vFAIL("Sequence (?&... not terminated");
    }
    else {
        if ((prefix == '+' || prefix == '-') && inRANGE(RExC_parse[1], '1', '9')) {
            numbering = prefix == '+' ? NU_FOLLOWING : NU_PREVIOUS;
            RExC_parse_inc_by(1);
        }
        else if (prefix == '+') {
            RExC_parse_inc_by(1);
            RExC_parse_inc_if_char();
            vFAIL("Illegal pattern");
        }
        else if (!inRANGE(prefix, '1', '9')) {
            return FALSE;
        }
        char *end;
        number = backref_value(RExC_parse, RExC_end, &end);
        if (!end) {
            while (RExC_parse < RExC_end && isDIGIT(*RExC_parse))
                RExC_parse_inc_by(1);
            vFAIL("Invalid reference to group");
        }
        RExC_parse_set(end);
    }
    if (*RExC_parse != ')')
        vFAIL("Expecting close bracket");
    RExC_parse_inc_by(1);
    if (numbering == NU_FOLLOWING && number > I32_MAX - RExC_npar)
        vFAIL("Invalid reference to group");
    if (number > U16_MAX)
        vFAIL("Reference to nonexistent group");

    nurex_node *node = nurex_open(pRExC_state, NU_CALL, start);
    /* A backward call sees the current arm's definitions. A forward
     * call must wait until the captures after it are known. */
    if (numbering == NU_PREVIOUS)
        number = number && number < RExC_logical_npar
               ? RExC_logical_first[RExC_logical_npar - number] : 0;
    else if (numbering == NU_FOLLOWING) {
        number += RExC_logical_npar - 1;
        if (number > U16_MAX)
            vFAIL("Reference to nonexistent group");
    }
    NUREX_REF_NUMBER(node) = (U16)number;
    NUREX_REF(node).name = name;
    NUREX_REF(node).numbering = numbering;
    NUREX_REF(node).end = RExC_parse - RExC_start - (name != NULL);
    nurex_close(pRExC_state);
    RExC_seen |= REG_RECURSE_SEEN;
    pRExC_state->nurex->features.calls = true;
    return TRUE;
}

/* Read the modifiers of (?flags) or (?flags:...), with RExC_parse just
 * past the "(?". The shared code parses the flags and updates
 * RExC_flags, and leaves RExC_parse at the ')' or ':' that ends
 * them. The checks before it raise the old compiler's diagnostics
 * for (?), (?$...), (?@...) and (?P...). */
static void
S_nurex_parse_inline_flags(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_INLINE_FLAGS;

    if (*RExC_parse == ')' && RExC_strict)
        ckWARNreg(RExC_parse + 1, "Empty (?) without any modifiers");
    if (RExC_parse == RExC_end)
        vFAIL("Sequence (? incomplete");
    if (*RExC_parse == '@' || *RExC_parse == '$') {
        const char prefix = *RExC_parse;
        RExC_parse_inc_by(1);
        vFAIL2("Sequence (?%c...) not implemented", (int)prefix);
    }
    if (*RExC_parse == 'P') {
        char * const seqstart = RExC_parse - 1;
        RExC_parse_inc_by(1);
        RExC_parse_inc_if_char();
        /* diag_listed_as: Sequence (?%s...) not recognized in regex;
           marked by <-- HERE in m/%s/ */
        vFAIL2utf8f("Sequence (%" UTF8f "...) not recognized",
                    UTF8fARG(UTF, RExC_parse - seqstart, seqstart));
    }
    parse_lparen_question_flags(pRExC_state);
}

/* The folds of a class in (*fold_classes:...) have to be known when the
 * pattern is compiled, and under /l they are not. This is an error whether
 * or not /i is on. */
static void
S_nurex_check_fold_classes_locale(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_FOLD_CLASSES_LOCALE;

    if (RExC_in_fold_classes && LOC)
        vFAIL("Locale rules are not allowed in (*fold_classes:...)");
}

/* What follows is in a (*fold_classes:...), whether the pattern has the
 * group or a string was returned in one. */
static void
S_nurex_begin_fold_classes(pTHX_ RExC_state_t *pRExC_state)
{
    struct nurex_tree *tree = pRExC_state->nurex;

    RExC_in_fold_classes = true;
    tree->features.explicit_folds = true;
    nurex_check_fold_classes_locale(pRExC_state);
    tree->features.fold_classes = true;
    tree->features.fold_class_counts = RExC_i_is_simple;
}

/* Read a backtracking control verb, (*VERB) or (*VERB:argument), with
 * RExC_parse at the '*'. (*:name) is (*MARK:name), and MARK is the
 * only verb that requires an argument. Every verb sets
 * REG_VERBARG_SEEN, with or without an argument, since any of them
 * makes the match depend on the order in which paths are tried.
 * (*fold_break) is read here too, but is not a verb. Return true for
 * (*EMPTY), leaving its closing parenthesis for the group parser. */
static bool
S_nurex_parse_verb(pTHX_ RExC_state_t *pRExC_state, const char *start)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_VERB;

    static const struct {
        const char *text;
        STRLEN length;
        enum nurex_verb verb;
    } verbs[] = {
        { STR_WITH_LEN("ACCEPT"), NU_ACCEPT },
        { STR_WITH_LEN("FAIL"), NU_FAIL },
        { STR_WITH_LEN("F"), NU_FAIL },
        { STR_WITH_LEN("MARK"), NU_MARK },
        { STR_WITH_LEN(""), NU_MARK },
        { STR_WITH_LEN("COMMIT"), NU_COMMIT },
        { STR_WITH_LEN("PRUNE"), NU_PRUNE },
        { STR_WITH_LEN("THEN"), NU_THEN },
        { STR_WITH_LEN("SKIP"), NU_SKIP }
    };

    const char * const word = RExC_parse + 1; /* past '*' */
    const char *end = word;
    bool has_upper = false;
    while (end < RExC_end && *end != ':' && *end != ')') {
        has_upper |= isUPPER(*end);
        end++;
    }
    const char * const colon = *end == ':' ? end : NULL;
    char *close = colon ? (char *)memchr(colon + 1, ')', RExC_end - colon - 1)
                        : (char *)end;
    if (!close || close == RExC_end) {
        RExC_parse_set(RExC_end);
        if (colon)
            vFAIL(has_upper ? "Unterminated verb pattern argument"
                            : "Unterminated '(*...' argument");
        vFAIL(has_upper ? "Unterminated verb pattern"
                        : "Unterminated '(*...' construct");
    }
    const STRLEN len = end - word;
    const bool labeled = colon && colon + 1 < close;

    if (!labeled && (memEQs(word, len, "E") || memEQs(word, len, "EMPTY"))) {
        RExC_parse_set(close);
        return true;
    }

    /* This has the form of a verb, but only tests the position, and that
     * is always true. It is a boundary to the passes that join literals or
     * move letters, and so it keeps those on either side apart. */
    if (IS_FOLD_BREAK_NAME(word, len)) {
        if (labeled) {
            RExC_parse_set(close);
            vFAIL3("Verb pattern '%.*s' may not have an argument", (int)len, word);
        }
        RExC_parse_set(close + 1);
        S_nurex_save_fold_break(aTHX_ pRExC_state, start);
        return false;
    }

    Size_t i = 0;
    while (i < C_ARRAY_LENGTH(verbs)
           && (len != verbs[i].length || memNE(word, verbs[i].text, len)))
        i++;
    if (i == C_ARRAY_LENGTH(verbs)) {
        RExC_parse_set(close + 1);
        if (has_upper || !len)
            vFAIL2utf8f("Unknown verb pattern '%" UTF8f "'",
                        UTF8fARG(UTF, len, word));
        vFAIL2utf8f("Unknown '(*...)' construct '%" UTF8f "'",
                    UTF8fARG(UTF, len, word));
    }

    const enum nurex_verb verb = verbs[i].verb;
    if (verb == NU_MARK && !labeled) {
        if (!len && !colon) {
            RExC_parse_set(close + 1);
            /* diag_listed_as: Unknown verb pattern '%s' in regex;
               marked by <-- HERE in m/%s/ */
            vFAIL("Unknown verb pattern ''");
        }
        RExC_parse_set(close);
        vFAIL3("Verb pattern '%.*s' has a mandatory argument", (int)len, word);
    }
    nurex_node *node = nurex_open(pRExC_state, NU_VERB, start);
    NUREX_VERB(node) = verb;
    if (verb == NU_ACCEPT)
        pRExC_state->nurex->features.accepts = true;
    if (labeled) {
        pRExC_state->nurex->features.named_verbs = true;
        NUREX_LABEL(node) =
            newSVpvn_flags(colon + 1, close - (colon + 1),
                           SVs_TEMP | (UTF ? SVf_UTF8 : 0));
    }
    RExC_parse_set(close + 1);
    nurex_close(pRExC_state);
    RExC_seen |= REG_VERBARG_SEEN;
    if (verb == NU_THEN)
        RExC_seen |= REG_CUTGROUP_SEEN;
    return false;
}

/* Say which kind of code block, if any, begins at start. *optimistic
 * is set for the two forms, (*{ ... }) and (**{ ... }), that make no
 * promise about how many times the code runs and so leave the
 * optimizer free. */
static enum nurex_eval_mode
S_nurex_parse_eval_mode(const char *start, const char *end, bool *optimistic)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_EVAL_MODE;

    const STRLEN len = end - start;
    *optimistic = FALSE;
    if (memBEGINs(start, len, "(?{"))
        return NU_NORMAL_EVAL;
    if (memBEGINs(start, len, "(??{"))
        return NU_DYNAMIC_EVAL;
    *optimistic = TRUE;
    if (memBEGINs(start, len, "(*{"))
        return NU_OPTIMISTIC_EVAL;
    /* A postponed pattern whose code is optimistic. What it
     * matches is as unknown as for (??{ ... }). */
    if (memBEGINs(start, len, "(**{"))
        return NU_DYNAMIC_EVAL;
    *optimistic = FALSE;
    return NU_NO_EVAL;
}

/* Add the node for a code block. The blocks were located before the
 * pattern reached the parser, so this only claims the one that starts
 * here and moves RExC_parse past its text. A block that is not
 * optimistic sets REG_PESSIMIZE_SEEN. */
static I32
S_nurex_parse_eval(pTHX_ RExC_state_t *pRExC_state, const char *start,
                    enum nurex_eval_mode mode, bool optimistic)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_EVAL;

    const U32 index = S_take_code_block(aTHX_ pRExC_state, start);
    const struct reg_code_block *cb = &pRExC_state->code_blocks->cb[index];
    if (index > U16_MAX)
        FAIL2("Too many code blocks (limit is %" UVuf ")", (UV)U16_MAX + 1);

    nurex_node *node = nurex_open(pRExC_state, NU_EVAL, start);
    NUREX_EVAL_ID(node) = (U16)index;
    NUREX_EVAL(node).mode = mode;
    NUREX_EVAL(node).optimistic = optimistic;
    NUREX_EVAL(node).fold_classes = RExC_in_fold_classes;
    NUREX_EVAL(node).flags = mode == NU_DYNAMIC_EVAL
                     ? RExC_flags & RXf_PMf_COMPILETIME : 0;
    RExC_parse_set(RExC_start + cb->end + 1);
    nurex_close(pRExC_state);
    RExC_seen_zerolen++;
    if (!optimistic)
        RExC_seen |= REG_PESSIMIZE_SEEN;
    /* The code can read $1 and return a pattern for it, which is a
     * backreference written in Perl. */
    if (mode == NU_DYNAMIC_EVAL) {
        pRExC_state->nurex->features.references = true;
        RExC_rx->intflags |= PREGf_DYNAMIC_EVAL;
    }

    /* Only the pattern that a (??{ ... }) returns can match text. */
    return mode == NU_DYNAMIC_EVAL ? NOT_A_TEST | POSTPONED : NOT_A_TEST;
}

/* Return true for a group whose arms the caller must parse. The caller
 * supplies the kind of a plain parenthesis under the current flags.
 * An explicit prefix can override it, as a named capture does under /n.
 *
 * A verb, call, code block, regex set or bare modifier is already
 * complete on return. Leave its quantifier flags in opening->flags and
 * return false. A bare modifier affects the rest of the enclosing arm
 * and any following arms, so the caller must leave RExC_flags alone. */
static bool
S_nurex_parse_opening(pTHX_ RExC_state_t *pRExC_state, U32 depth,
                      nurex_group_opening *opening)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_OPENING;

    const char * const start = RExC_parse;
    bool optimistic;
    const enum nurex_eval_mode mode = nurex_parse_eval_mode(start, RExC_end,
                                                            &optimistic);
    if (mode != NU_NO_EVAL) {
        opening->flags = nurex_parse_eval(pRExC_state, start, mode, optimistic);
        return false;
    }
    RExC_parse_inc_by(1);
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
    char * const group_start = RExC_parse;
    opening->group_start = group_start;
    if (group_start != start + 1) {
        if (*RExC_parse == '?') {
            RExC_parse_inc_by(1);
            vFAIL("In '(?...)', the '(' and '?' must be adjacent");
        }
        if (*RExC_parse == '*') {
            RExC_parse_inc_by(1);
            if (isUPPER(*RExC_parse))
                vFAIL("In '(*VERB...)', the '(' and '*' must be adjacent");
            vFAIL("In '(*...)', the '(' and '*' must be adjacent");
        }
    }
    const char *body = group_start;
    const enum nurex_group_prefix prefix =
        nurex_parse_group_prefix(&body, RExC_end);
    opening->prefix = prefix;
    RExC_parse_set((char *)body);
    if (prefix != NU_NO_GROUP_PREFIX) {
        if (*group_start == '*') {
            if (body[-1] != ':')
                vFAIL2utf8f("'(*%" UTF8f "' requires a terminating ':'",
                            UTF8fARG(UTF, body - group_start - 1,
                                     group_start + 1));
            if (!memchr(body, ')', RExC_end - body)) {
                RExC_parse_set(RExC_end);
                vFAIL("Unterminated '(*...' argument");
            }
        }
        if (prefix == NU_CLEAR_GROUP || prefix == NU_RETAIN_GROUP) {
            const bool clear = prefix == NU_CLEAR_GROUP;
            if (RExC_in_branch_reset)
                vFAIL("Capture mode cannot change inside a branch reset group");
            RExC_clear_capture_mode = clear;
            opening->kind = NU_CHOICE;
        }
        else if (prefix == NU_FOLD_CLASSES_GROUP) {
            S_nurex_begin_fold_classes(aTHX_ pRExC_state);
            opening->kind = NU_CHOICE;
        }
        else if (prefix == NU_SCRIPT_GROUP
                 || prefix == NU_ATOMIC_SCRIPT_GROUP)
        {
            if (SWITCHES_TO_UNI_RULES)
                nurex_note_unicode_promotion(pRExC_state);
            opening->kind = NU_SCRIPT_RUN;
        }
        else {
            opening->kind = prefix == NU_ATOMIC_GROUP
                          ? NU_ATOMIC : NU_ASSERTION;
        }
        if (opening->kind == NU_ATOMIC || prefix == NU_ATOMIC_SCRIPT_GROUP)
            pRExC_state->nurex->features.commits = true;
        if (opening->kind == NU_ASSERTION && body == RExC_end
            && *group_start == '?')
            vFAIL3("Sequence (%.*s... not terminated",
                   (int)(body - group_start), group_start);
    }
    else if (*RExC_parse == '*') {
        const U32 id = pRExC_state->nurex->count;
        if (!nurex_parse_verb(pRExC_state, start)) {
            if (pRExC_state->nurex->nodes[id]->kind == NU_VERB)
                opening->flags = HAS_VERB;
            return false;
        }
        opening->kind = NU_CHOICE;
    }
    else if (*RExC_parse == '?') {
        RExC_parse_inc_by(1);
        if (*RExC_parse == '|') {
            opening->kind = NU_RESET;
            RExC_in_branch_reset = true;
            RExC_parse_inc_by(1);
        }
        else if (*RExC_parse == ':') {
            opening->kind = NU_CHOICE;
            RExC_parse_inc_by(1);
        }
        else if (*RExC_parse == '(') {
            opening->kind = NU_CONDITIONAL;
        }
        else if (*RExC_parse == '[') {
            RExC_parse_inc_by(1);
            nurex_parse_regex_set(pRExC_state, start, depth);
            opening->flags = HASWIDTH;
            return false;
        }
        else if (nurex_parse_call(pRExC_state, start)) {
            opening->flags = POSTPONED;
            return false;
        }
        else {
            if (*RExC_parse == 'P' && RExC_parse[1] == '<')
                RExC_parse_inc_by(1);
            const char open = *RExC_parse;
            if (open == '<' || open == '\'') {
                const char close = open == '<' ? '>' : '\'';
                RExC_parse_inc_by(1);
                char * const name_start = RExC_parse;
                opening->name = reg_scan_name(pRExC_state, REG_RSN_RETURN_NAME);
                if (RExC_parse == name_start || *RExC_parse != close)
                    vFAIL2("Sequence (?%c... not terminated", open);
                RExC_parse_inc_by(1);
                opening->kind = NU_CAPTURE;
            }
            else {
                if (*RExC_parse == '^')
                    RExC_in_fold_classes = false;
                nurex_parse_inline_flags(pRExC_state);
                nurex_check_fold_classes_locale(pRExC_state);
#ifdef DEBUGGING
                /* Mark only parsed modifiers. Text resembling a flag
                 * change inside a class or Perl block stays verbatim. */
                const struct nurex_tree *tree = pRExC_state->nurex;
                if (tree->spelling && !(RExC_flags & RXf_PMf_EXTENDED)
                    && (start[2] == '^'
                        || memchr(start, 'x', RExC_parse - start)))
                    memset(tree->spelling + (start - RExC_start) + 2,
                           NU_LAYOUT_FLAGS, RExC_parse - (start + 2));
#endif
                const bool bare = *RExC_parse == ')';
                RExC_parse_inc_by(1);
                if (bare) {
                    pRExC_state->nurex->features.flag_changes = true;
                    opening->flags = TRYAGAIN;
                    return false;
                }
                opening->kind = NU_CHOICE;
            }
        }
    }
    return true;
}

/* Give this capture its own physical buffer, even if a branch reset
 * has reused its logical number. */
static nurex_node *
S_nurex_open_capture(pTHX_ RExC_state_t *pRExC_state, const char *start,
                     SV *name)
{
    PERL_ARGS_ASSERT_NUREX_OPEN_CAPTURE;

    struct nurex_tree *tree = pRExC_state->nurex;
    const I32 capture = RExC_npar;
    if (capture > MAX_CAPTURE_GROUPS)
        FAIL2("Too many capture groups (limit is %" UVuf ")",
              (UV)MAX_CAPTURE_GROUPS);
    if ((U32)capture >= tree->capture_capacity) {
        const U32 capacity = MIN(U16_MAX, MAX(8, 2 * tree->capture_capacity));
        Renew(tree->captures, capacity, nurex_capture);
        Renew(RExC_logical_first, capacity, I32);
        tree->capture_capacity = capacity;
    }
    nurex_node *group = nurex_open(pRExC_state, NU_CAPTURE, start);
    NUREX_CAPTURE_ID(group) = (U32)capture;
    tree->captures[capture].name = name;
    tree->captures[capture].node = tree->current;
    RExC_logical_first[RExC_logical_npar] = capture;
    tree->captures[capture].logical = (U16)RExC_logical_npar++;
    RExC_npar++;
    NUREX_CURSOR(tree->current, "open capture");
    return group;
}

/* Whether there is nothing from here to the last node, other than what an
 * empty lookaround has left. */
static bool
S_nurex_only_droppable(const struct nurex_tree *tree, U32 id)
{
    while (id < tree->count && tree->nodes[id]->droppable)
        id++;
    return id == tree->count;
}

/* Parse all arms, leaving the closing parenthesis for the caller.
 * A conditional's test, if represented by a child, is already in the
 * tree. Its yes and no arms start here, even when either is empty. */
static I32
S_nurex_parse_arms(pTHX_ RExC_state_t *pRExC_state, nurex_node *group,
                   U32 depth, UV limit)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_ARMS;

    struct nurex_tree *tree = pRExC_state->nurex;
    SV *logical_first_saved = NULL;
    I32 flags = 0;

    /* Only the logical numbering rewinds between reset arms. The executor
     * needs distinct physical buffers for capture clearing. */
    const I32 first_logical = RExC_logical_npar;
    I32 next_logical = first_logical;
    const U32 first_arm = tree->count;
    bool seen_empty_arm = false;
    bool seen_break_arm = false;
    I32 split_form = NU_WRITTEN_EMPTY;
    U32 pieces = 0;     /* Not counting flag changes and empty patterns */
    for (;;) {
        lint_begin_arm(pRExC_state);
        skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
        const U32 arm = tree->count;
        nurex_open(pRExC_state, NU_SEQUENCE, RExC_parse);
        NUREX_CURSOR(arm, "begin sequence");
        NUREX_PARSE(arm, "begin alternative");
        const char *piece_start = RExC_parse;
        while (RExC_parse < RExC_end
               && *RExC_parse != '|' && *RExC_parse != ')')
        {
            const U32 count = tree->count;
            NUREX_CURSOR(arm, "read atom");
            lint_begin_part(pRExC_state);
            lint_begin_atom(pRExC_state, RExC_parse);
            const I32 piece_flags = nurex_parse_atom(pRExC_state, depth, limit,
                                                     piece_start);
            lint_end_part(pRExC_state, !(piece_flags & TRYAGAIN));
            if (!(piece_flags & TRYAGAIN)) {
                const I32 shape = piece_flags & (NU_WRITTEN_EMPTY|NU_LONE_CARET);
                if (split_form == NU_WRITTEN_EMPTY)
                    split_form = shape;
                else if (shape != NU_WRITTEN_EMPTY)
                    split_form = 0;
                flags |= piece_flags & ~(NU_WRITTEN_EMPTY|NU_LONE_CARET);
                pieces += shape != NU_WRITTEN_EMPTY;
            }
            if (tree->count != count) {
                if (tree->nodes[count]->after == count + 1)
                    NUREX_CURSOR(count,
                                 nurex_kind_name(tree->nodes[count]->kind));
            }
            /* An empty group adds no node, but is a piece */
            if (tree->count != count || !(piece_flags & TRYAGAIN))
                piece_start = RExC_parse;
            /* An atom that adds no node can still have changed one. */
            NUREX_PARSE(tree->count == count ? arm : count,
                        tree->count == count ? "read atom"
                        : tree->nodes[count]->first_child ? "finish group"
                        : "add atom");
        }
        NUREX_CURSOR(arm, *RExC_parse == '|' ? "next alternative"
                         : *RExC_parse == ')' ? "close group"
                         : group->up ? "expected )" : "end pattern");
        nurex_close(pRExC_state);
        lint_end_arm(pRExC_state);
        if (group->kind == NU_RESET) {
            keep_logical_first(pRExC_state, &logical_first_saved,
                               first_logical);
            next_logical = MAX(next_logical, RExC_logical_npar);
        }

        /* An arm with nothing but breaks is empty without them. If only one
         * of two arms would then be needed, mark the later one. */
        if (group->kind != NU_CONDITIONAL && !(RExC_seen & REG_VERBARG_SEEN)
            && !tree->retries_counted && S_nurex_only_droppable(tree, arm + 1)
            && (tree->count > arm + 1 || seen_break_arm))
        {
            tree->nodes[arm]->droppable = seen_empty_arm || seen_break_arm;
            seen_break_arm = true;
        }

        /* A second empty arm starts from the state the first one left
         * and fails the same way, so only the first is kept. Without
         * this (?:|) is a choice, and nesting it multiplies the paths
         * a failing match must try. With one arm it would be a plain group,
         * so keep both after a verb. See reg_cut_rule. A code block that
         * is not optimistic can count the attempts, so keep them for that
         * too, as S_nurex_drop_duplicates() does with other arms. */
        if (tree->count == arm + 1 && group->kind != NU_CONDITIONAL
            && !(RExC_seen & REG_VERBARG_SEEN) && !tree->retries_counted)
        {
            if (seen_empty_arm) {
                nurex_node * const empty = tree->nodes[arm];
                group->last_child = empty->prev;
                empty->prev->next = NULL;
                tree->count = arm;
            }
            seen_empty_arm = true;
        }
        if (tree->count == arm)
            NUREX_PARSE(tree->current, "drop empty alternative");
        else
            NUREX_PARSE(arm, "end alternative");
        if (*RExC_parse != '|')
            break;
        if (group->kind == NU_CONDITIONAL) {
            if (NUREX_REF(group).predicate == NU_DEFINE)
                vFAIL("(?(DEFINE)....) does not allow branches");
            if (arm != first_arm) {
                RExC_parse_inc_by(1);
                if (RExC_parse == RExC_end)
                    vFAIL("Switch (?(condition)... not terminated");
                vFAIL("Switch (?(condition)... contains too many branches");
            }
        }
        RExC_parse_inc_by(1);
        split_form = 0;
        pieces++;       /* The other arm counts, even if it is empty */
        if (group->kind == NU_RESET)
            RExC_logical_npar = first_logical;
    }
    if (group->kind == NU_RESET) {
        RExC_logical_npar = next_logical;
        if (logical_first_saved)
            Copy(SvPVX_const(logical_first_saved),
                 RExC_logical_first + first_logical,
                 next_logical - first_logical, I32);

        /* Without captures, or with one alternative, there is no number
         * to share. Every pass can then treat it as the plain group it is.
         * Letters in it can join those beside it. */
        if (next_logical == first_logical || group->first_child == group->last_child)
            group->kind = NU_CHOICE;
    }

    /* An atomic group around nothing has nothing to commit to, but it is not
     * a plain group either. */
    if (group->kind == NU_ATOMIC && S_nurex_only_droppable(tree, first_arm + 1)
        && !(RExC_seen & REG_VERBARG_SEEN))
        group->kind = NU_CHOICE;
    if (pieces != 1)
        flags &= ~ONLY_START_ANCHOR;
    return flags | split_form;
}

/* The group has just closed. Its subtree still occupies the end of
 * the preorder index, so unlinking it and rewinding the count agree.
 * Keep an empty operand for a quantifier or a conditional test. A brace
 * that starts no quantifier needs it too, to be reported.
 *
 * A lookaround is a break for a fold, even an empty one. Such a fold needs
 * /ii, which can come later in the pattern, so if /i is simple leave a
 * (*fold_break) in place of the lookaround. A group with nothing else in it
 * becomes one too, or stays if it has more arms. S_nurex_settle_breaks()
 * drops those that no fold can cross. */
static void
S_nurex_drop_empty_group(pTHX_ RExC_state_t *pRExC_state, nurex_node *group,
                         U32 group_id)
{
    PERL_ARGS_ASSERT_NUREX_DROP_EMPTY_GROUP;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (!S_nurex_only_droppable(tree, group_id + 2))
        return;
    /* The edges of a lookaround are breaks already. */
    if (group->kind == NU_ASSERTION && tree->count > group_id + 2) {
        nurex_node *body = group->first_child;
        body->first_child = body->last_child = body->next = NULL;
        group->last_child = body;
        group->after = body->after = tree->count = group_id + 2;
    }
    if (group->up->kind == NU_CONDITIONAL)
        return;
    /* An empty assertion keeps a (*COMMIT) from being directly before a \G.
     * Either can be in a group next to it. */
    if (group->kind != NU_CHOICE && (RExC_seen & REG_VERBARG_SEEN))
        return;
    if (group->kind != NU_CHOICE
        && !(group->kind == NU_ASSERTION
             && (NUREX_ASSERTION(group) == NU_POSITIVE_LOOKAHEAD
                 || NUREX_ASSERTION(group) == NU_POSITIVE_LOOKBEHIND)))
        return;

    char *next = RExC_parse;
    skip_to_be_ignored_text(pRExC_state, &next, false);
    if (*next == '{' || S_nurex_is_quantifier(next, RExC_end, cBOOL(UTF)))
        return;

    if (RExC_i_is_simple
        && (group->kind == NU_ASSERTION || tree->count > group_id + 2))
    {
        tree->features.droppable = true;
        bool just_breaks = group->kind == NU_ASSERTION
                        || group->first_child == group->last_child;
        for (U32 id = group_id; id < tree->count; id++) {
            nurex_node *node = tree->nodes[id];
            node->droppable = true;
            just_breaks &= id < group_id + 2 || node->kind == NU_BOUNDARY;
        }
        if (!just_breaks)
            return;
        group->kind = NU_BOUNDARY;
        group->op = BOUNDU;
        NUREX_BOUNDARY(group) = NU_FOLD_BREAK;
        group->first_child = group->last_child = NULL;
        group->after = tree->count = group_id + 1;
        return;
    }

    if (group->prev)
        group->prev->next = NULL;
    else
        group->up->first_child = NULL;
    group->up->last_child = group->prev;
    tree->count = group_id;
}

/* Parse one parenthesised construct, or the whole pattern when no node
 * exists yet.
 *
 * nurex_parse_opening() distinguishes groups from complete atoms
 * such as calls and verbs. Parse a group's arms with the flags
 * set by the opening, then restore the enclosing modes at the closing
 * parenthesis. A conditional reads its test before the first arm.
 *
 * The result uses flag bits of the old parser. HASWIDTH says the
 * construct can consume text. POSTPONED says it can match a call or a
 * (??{ ... }), whose width the parser does not know. A construct with
 * neither can only match the empty string, whatever is inside it, and
 * the quantifier parser warns about repeating it, but for one with
 * NU_CANNOT_MATCH. The count is dropped unless NOT_A_TEST says that
 * there is a capture group or a code block in it, or a call or a verb in
 * a lookaround. HAS_VERB reports a verb to the lookaround around it, and
 * to a repeat in clear capture mode, which can backtrack into it.
 * ONLY_START_ANCHOR says it is a ^ or \A alone in plain or branch reset
 * groups, but for empty patterns beside it. A literal brace can follow
 * that.
 *
 * depth counts in steps of four for each parenthesis, as the old
 * parser does (see "Each open parenthesis adds four levels of
 * recursion" in regcomp.c), so that ${^RE_COMPILE_RECURSION_LIMIT}
 * means the same under both compilers. */
static I32
S_nurex_parse_choice(pTHX_ RExC_state_t *pRExC_state, enum nurex_kind kind,
                     U32 depth, UV limit)
{
    PERL_ARGS_ASSERT_NUREX_PARSE_CHOICE;

    struct nurex_tree *tree = pRExC_state->nurex;
    const char * const start = RExC_parse;
    const bool grouped = tree->count > 0;
    const U32 enclosing_flags = RExC_flags;
    const bool enclosing_fold_classes = RExC_in_fold_classes;
    const bool enclosing_clear = RExC_clear_capture_mode;
    const bool enclosing_reset = RExC_in_branch_reset;
    nurex_group_opening opening = { .kind = kind };
    I32 test_flags = 0;     /* From the test of a conditional */
    if (depth > limit) {
        if (grouped)
            RExC_parse_inc_by(1); /* Mark the excessive opening paren. */
        vFAIL("Too many nested open parens");
    }

    if (grouped && !nurex_parse_opening(pRExC_state, depth, &opening))
        return opening.flags;

    kind = opening.kind;
    const enum nurex_group_prefix prefix = opening.prefix;
    nurex_node *group = kind == NU_CAPTURE
                      ? nurex_open_capture(pRExC_state, start, opening.name)
                      : nurex_open(pRExC_state, kind, start);
    NUREX_PARSE(tree->current, "open group");
    if (kind == NU_SCRIPT_RUN)
        NUREX_ATOMIC_RUN(group) = prefix == NU_ATOMIC_SCRIPT_GROUP;
    else if (kind == NU_CONDITIONAL) {
        enum nurex_predicate predicate;
        SV *name = NULL;
        U32 capture_test = 0;
        const char *body = RExC_parse + 1;
        const enum nurex_group_prefix test =
            nurex_parse_group_prefix(&body, RExC_end);
        bool optimistic;
        const enum nurex_eval_mode mode =
            nurex_parse_eval_mode(RExC_parse, RExC_end, &optimistic);
        if (mode == NU_NORMAL_EVAL || mode == NU_OPTIMISTIC_EVAL) {
            predicate = NU_TEST_EVAL;
            test_flags = nurex_parse_eval(pRExC_state, RExC_parse,
                                          mode, optimistic);
        }
        else if (inRANGE(test, NU_POSITIVE_LOOKAHEAD, NU_NEGATIVE_LOOKBEHIND)) {
            predicate = NU_TEST_ASSERTION;
            lint_begin_part(pRExC_state);
            lint_begin_atom(pRExC_state, RExC_parse);
            test_flags = nurex_parse_choice(pRExC_state, NU_ASSERTION,
                                            depth + 4, limit);
            lint_end_part(pRExC_state, true);
        }
        else {
            RExC_parse_inc_by(1);
            predicate = nurex_parse_condition(pRExC_state, &name,
                                &capture_test, &NUREX_REF(group).end);
        }
        NUREX_REF(group).name = name;
        NUREX_REF(group).target = capture_test;
        NUREX_REF(group).predicate = predicate;
    }
    else if (kind == NU_ASSERTION) {
        NUREX_ASSERTION(group) = prefix;
        RExC_seen_zerolen++;
    }

    I32 flags = nurex_parse_arms(pRExC_state, group, depth, limit);
    /* A lookaround matches no text, whatever is in it. A call in it may
     * lead to a capture group or a code block, so it counts as one here.
     * The groups in a DEFINE match only when called. */
    if (kind == NU_ASSERTION)
        flags = flags & (NOT_A_TEST | POSTPONED | HAS_VERB) ? NOT_A_TEST : 0;
    else if (kind == NU_CONDITIONAL && NUREX_REF(group).predicate == NU_DEFINE)
        flags = 0;
    else if (kind == NU_CAPTURE)
        flags |= NOT_A_TEST;
    flags |= test_flags;
    if (kind != NU_CHOICE && kind != NU_RESET)
        flags &= ~(ONLY_START_ANCHOR|NU_WRITTEN_EMPTY|NU_LONE_CARET);
    if (grouped) {
        if (*RExC_parse != ')') {
            if (kind == NU_CONDITIONAL)
                vFAIL("Switch (?(condition)... not terminated");
            RExC_parse_set(opening.group_start);
            vFAIL("Unmatched (");
        }
        if (kind == NU_CAPTURE)
            NUREX_CURSOR(tree->current, "close capture");
        RExC_parse_inc_by(1);
        RExC_in_fold_classes = enclosing_fold_classes;
        RExC_clear_capture_mode = enclosing_clear;
        RExC_in_branch_reset = enclosing_reset;
        RExC_flags = enclosing_flags | (RExC_flags & RXf_PMf_KEEPCOPY);
        if (DEPENDS_SEMANTICS && toUSE_UNI_CHARSET_NOT_DEPENDS)
            set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
    }
    const U32 group_id = tree->current;
    nurex_close(pRExC_state);

    if (group_id)
        nurex_drop_empty_group(pRExC_state, group, group_id);
    if (group_id && tree->count == group_id)
        NUREX_PARSE(tree->current, "drop empty group");
    else
        NUREX_PARSE(group_id, "close group");
    if (prefix == NU_POSITIVE_LOOKBEHIND || prefix == NU_NEGATIVE_LOOKBEHIND)
        RExC_seen |= REG_LOOKBEHIND_SEEN;
    return flags;
}

/* Parse the whole pattern into pRExC_state->nurex. Nurex has no
 * fallback to the old compiler, so anything left over after the top
 * level choice is an error. In a debugging build the parser can also
 * keep a map of how the source was spelled. re::optimize, which
 * passes 'output', and some debug flags use it to print the pattern
 * back. */
static void
S_nurex_parse(pTHX_ RExC_state_t *pRExC_state, SV *output)
{
    PERL_ARGS_ASSERT_NUREX_PARSE;

    nurex_begin(pRExC_state);
    RExC_in_fold_classes = false;
    if (RExC_pm_flags & PMf_FOLD_CLASSES) {
        RExC_rx->intflags |= PREGf_FOLD_CLASSES;
        S_nurex_begin_fold_classes(aTHX_ pRExC_state);
    }

    SV * const max_open = get_sv(RE_COMPILE_RECURSION_LIMIT, GV_ADD);
    if (!SvIOK(max_open))
        sv_setiv(max_open, RE_COMPILE_RECURSION_INIT);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
#ifdef DEBUGGING
    pRExC_state->nurex->output = output;
    bool spelling = output != NULL;
    DEBUG_r({
        spelling |= DEBUG_v_TEST || RE_DEBUG_FLAG(RE_DEBUG_EXTRA_PRETTY
                       | RE_DEBUG_EXTRA_DEPARSE | RE_DEBUG_COMPILE_OPTIMISE);
    });
    if (spelling && RExC_end > RExC_start) {
        Newxz(pRExC_state->nurex->spelling, RExC_end - RExC_start, U8);
        SAVEFREEPV(pRExC_state->nurex->spelling);
    }
#else
    PERL_UNUSED_ARG(output);
#endif
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (RE_DEBUG_FLAG(RE_DEBUG_EXTRA_AST)) {
        pRExC_state->nurex->parse_rows = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        pRExC_state->nurex->parse_count = 0;
    }
#endif
    DEBUG_DUMP_r(re_printf("nurex compiler\n"));
    DEBUG_r({
        if (DEBUG_v_TEST || RE_DEBUG_FLAG(RE_DEBUG_COMPILE_CURSOR)) {
            RExC_lastparse = NULL;
            pRExC_state->nurex->cursor = sv_newmortal();
            re_printf("\nnurex parser\n"
                      "Remaining input          | Byte| Node   Action\n");
        }
    });
    const UV limit = 4 * (UV)SvIV(max_open);
    const I32 flags = nurex_parse_choice(pRExC_state, NU_CHOICE, 1, limit);
    pRExC_state->nurex->split_caret = cBOOL(flags & NU_LONE_CARET);
#ifdef DEBUGGING
    pRExC_state->nurex->index_current = true;
#endif
    if (RExC_parse != RExC_end) {
        RExC_parse_inc_safe();
        vFAIL("Unmatched )");
    }
}

#undef NUREX_CURSOR
#undef NUREX_PARSE
