/*
 *     Special Circumstances had always been the Contact section's
 *     moral espionage weapon, the very cutting edge of the Culture's
 *     interfering diplomatic policy, the elite of the elite, in a
 *     society which abhorred elitism.
 *
 *     [Iain M. Banks, _Consider Phlebas_]
 */

/* Nu-regex: a regular expression compiler that builds a tree first.
 *
 * The old compiler writes regnodes as it parses and then studies the
 * program to find out what it can optimize. Nu-regex parses into a
 * tree, reasons about the tree, and writes the program last, so that
 * each optimization is a statement about the pattern and not about
 * the instructions that happen to have been emitted. Its programs use
 * the same instruction set and run on the same executor in regexec.c.
 *
 * The passes in order. nurex_parse() is called first and
 * nurex_compile_tree() runs the rest:
 *
 *   parse      regcomp_nurex_parse.inc    pattern text to tree
 *   bind       this file                  capture names and numbers,
 *                                         references, UTF-8, literals
 *   rewrite    regcomp_nurex_rewrite.c    equivalent but cheaper tree
 *   analyse    regcomp_nurex_analyze.c    widths, loop kinds, and the
 *              regcomp_nurex_search.inc   search plan
 *   emit       regcomp_nurex_emit.inc     tree to regnodes, and the
 *                                         plan to the regexp's fields
 *
 * Only the rewrite pass changes the shape of the tree. The passes
 * after it use the preorder index, which is rebuilt once rewriting
 * has finished.
 *
 * This file includes the parser and the emitter and is itself
 * included into regcomp.c, because parsing and emission use its
 * static helpers. The rewrite and analysis passes are compiled on
 * their own. ext/re builds a second copy of all of it with debugging
 * output enabled. */

#include "regcomp_nurex_inline.h"

#include "regcomp_nurex_parse.inc"

/* Once the pattern has been read, publish what it learned about
 * captures: register each group's name, and when a branch reset made
 * some groups share a number, build the tables that map between
 * logical numbers, which the user sees, and physical ones, which the
 * executor uses. The backward loop makes a logical number map to the
 * first physical group that carries it. */
static void
S_nurex_index_captures(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_INDEX_CAPTURES;

    struct nurex_tree *tree = pRExC_state->nurex;
    tree->single_captures = RExC_logical_npar == RExC_npar;
    for (I32 id = 1; id < RExC_npar; id++) {
        SV *name = tree->captures[id].name;
        if (name)
            S_register_named_capture(aTHX_ pRExC_state, name, id);
    }

    if (!tree->single_captures) {
        Newxz(RExC_logical_to_parno, RExC_npar, I32);
        Newxz(RExC_parno_to_logical, RExC_npar, I32);
        for (I32 id = RExC_npar - 1; id > 0; id--) {
            const U16 logical = tree->captures[id].logical;
            RExC_parno_to_logical[id] = logical;
            RExC_logical_to_parno[logical] = id;
        }
    }
}

/* Return the entry for a capture name: an SV whose buffer is an array
 * of the physical numbers of the groups with that name. NULL if the
 * pattern has no such group. */
static SV *
S_nurex_named_captures(pTHX_ RExC_state_t *pRExC_state, SV *name)
{
    PERL_ARGS_ASSERT_NUREX_NAMED_CAPTURES;

    HE *entry = RExC_paren_names
              ? hv_fetch_ent(RExC_paren_names, name, 0, 0)
              : NULL;
    return entry ? HeVAL(entry) : NULL;
}

/* Each byte in the original byte pattern becomes one character in the
 * published pattern. Translate only the position of a failed reference. */
static void
S_nurex_reference_position(RExC_state_t *pRExC_state, U32 offset)
{
    PERL_ARGS_ASSERT_NUREX_REFERENCE_POSITION;

    if (pRExC_state->nurex->need_utf8)
        RExC_parse_set((char *)utf8_hop((const U8 *)RExC_start, offset));
    else
        RExC_parse_set(RExC_start + offset);
}

/* Find the capture that a forward relative call means, or return 0 if
 * there is none. The call prefers its own arm of a branch reset, then
 * the arm around that, and otherwise goes to the first capture with
 * the number, as an absolute (?N) does. */
static I32
S_nurex_forward_call_target(const RExC_state_t *pRExC_state,
                            const nurex_node *call)
{
    PERL_ARGS_ASSERT_NUREX_FORWARD_CALL_TARGET;

    const nurex_capture * const captures = pRExC_state->nurex->captures;
    const I32 logical = (I32)NUREX_REF_NUMBER(call);
    if (logical >= RExC_logical_npar)
        return 0;
    if (!RExC_logical_to_parno)
        return logical;
    for (const nurex_node *arm = call->up; arm->up; arm = arm->up) {
        if (arm->up->kind != NU_RESET)
            continue;
        for (U32 id = arm->capture_floor + 1; id <= arm->last_capture; id++) {
            if (captures[id].logical == logical)
                return (I32)id;
        }
    }
    return RExC_logical_to_parno[logical];
}

/* Fill in the physical group that each backreference and call means,
 * and the group behind a name used by any of them or by a conditional.
 * This has to wait until the whole pattern has been read, because a
 * name or number may refer to a group that comes later. A name binds
 * to the first group that carries it. A conditional that tests a
 * number already holds a physical one, and a call of the whole
 * pattern has target zero. A reference to a group that does not
 * exist is reported at the position where the reference ended. */
static void
S_nurex_bind_references(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_BIND_REFERENCES;

    struct nurex_tree *tree = pRExC_state->nurex;
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *node = tree->nodes[i];
        const bool call = node->kind == NU_CALL;
        if (node->kind != NU_BACKREF && node->kind != NU_CONDITIONAL && !call)
            continue;
        if (NUREX_REF(node).name) {
            SV *captures = nurex_named_captures(pRExC_state, NUREX_REF(node).name);
            if (!captures) {
                nurex_reference_position(pRExC_state, NUREX_REF(node).end);
                vFAIL("Reference to nonexistent named group");
            }
            NUREX_REF(node).target = (U32)*(const I32 *)SvPVX(captures);
            continue;
        }
        /* Numbered predicates use physical IDs. */
        if (node->kind == NU_CONDITIONAL)
            continue;
        I32 number = NUREX_REF_NUMBER(node);
        if (NUREX_REF(node).numbering == NU_FOLLOWING)
            number = nurex_forward_call_target(pRExC_state, node);
        else if (NUREX_REF(node).numbering == NU_ABSOLUTE) {
            if (number >= RExC_logical_npar)
                number = -1;
            else if (number && RExC_logical_to_parno)
                number = RExC_logical_to_parno[number];
        }
        const bool whole = call && NUREX_REF(node).numbering == NU_ABSOLUTE
                         && !NUREX_REF_NUMBER(node);
        if (number < (whole ? 0 : 1) || number >= RExC_npar) {
            nurex_reference_position(pRExC_state, NUREX_REF(node).end);
            vFAIL("Reference to nonexistent group");
        }
        NUREX_REF(node).target = (U16)number;
    }
}

/* Tell warn_ignored_keeps() which groups hold a \K, another group or a
 * call, as the old parser does while it reads them. */
static void
S_nurex_note_group_uses(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_NOTE_GROUP_USES;

    const struct nurex_tree *tree = pRExC_state->nurex;
    for (U32 id = 1; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        const bool call = node->kind == NU_CALL;
        const bool keep = node->kind == NU_ANCHOR && node->op == KEEPS;
        if (!call && !keep && node->kind != NU_CAPTURE)
            continue;

        I32 from = 0;
        bool in_lookaround = false;
        for (const nurex_node *around = node->up; around; around = around->up) {
            if (around->kind == NU_ASSERTION)
                in_lookaround = true;
            else if (from)
                continue;
            else if (around->kind == NU_CAPTURE)
                from = (I32)NUREX_CAPTURE_ID(around);
            else if (around->kind == NU_CONDITIONAL
                     && NUREX_REF(around).predicate == NU_DEFINE)
                from = NO_GROUP;
        }

        U32 end = 0;
        if (call && in_lookaround) {
            char * const parse = RExC_parse;
            /* For a name the recorded end is that of the name itself */
            nurex_reference_position(pRExC_state, NUREX_REF(node).end
                                               + (NUREX_REF(node).name != NULL));
            end = (U32)(RExC_parse - RExC_start);
            RExC_parse_set(parse);
        }
        note_group_use(pRExC_state, from,
                       keep ? RUNS_KEEP
                            : (I32)(call ? NUREX_REF(node).target
                                         : NUREX_CAPTURE_ID(node)),
                       end);
    }
}

/* Whether the call 'id' is an alternative of the group it calls and is in,
 * with nothing else in it that can match text. The rules are those of
 * self_call_adds_nothing(). */
static bool
S_nurex_self_call_adds_nothing(const struct nurex_tree *tree, U32 id, U32 group)
{
    bool is_alternative = false;
    do {
        const U32 up = tree->nodes[id]->parent;
        const nurex_node * const parent = tree->nodes[up];
        if (tree->nodes[id]->quantified)
            return false;

        switch (parent->kind) {
            case NU_CAPTURE:
                if (up != group)
                    return false;
                /* FALLTHROUGH */
            case NU_CHOICE:
            case NU_RESET:
            case NU_ATOMIC:
                if (parent->first_child != parent->last_child)
                    is_alternative = true;
                break;

            case NU_SEQUENCE:
                /* Look at all that is beside the call */
                for (U32 other = up + 1; other < parent->after; ) {
                    const nurex_node * const node = tree->nodes[other];
                    if (other == id) {
                        other = node->after;
                        continue;
                    }
                    if (node->quantified)
                        return false;
                    switch (node->kind) {
                        case NU_ASSERTION:
                            other = node->after;
                            continue;
                        case NU_CHOICE:
                        case NU_RESET:
                            if (node->first_child != node->last_child)
                                return false;
                            break;
                        case NU_EVAL:
                            if (NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL)
                                return false;
                            break;
                        case NU_SEQUENCE:
                        case NU_ANCHOR:
                        case NU_BOUNDARY:
                            break;
                        default:
                            return false;
                    }
                    other++;
                }
                break;

            default:
                return false;
        }
        id = up;
    } while (id != group);
    return is_alternative;
}

/* Refuse a lookbehind that can call a group it is in, and mark the calls
 * that do not add to the length of the group they are in. The rules are
 * those of check_lookbehind_calls() and self_call_adds_nothing(). */
static void
S_nurex_check_lookbehind_calls(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_LOOKBEHIND_CALLS;

    const struct nurex_tree *tree = pRExC_state->nurex;
    assert(tree->index_current);
    bool *called;           /* the groups found so far */
    U32 *pending;           /* those still to be searched */
    ENTER;
    Newx(called, RExC_npar, bool);
    SAVEFREEPV(called);
    Newx(pending, RExC_npar, U32);
    SAVEFREEPV(pending);

    for (U32 behind = 0; behind < tree->count; behind++) {
        if (!nurex_is_lookbehind(tree->nodes[behind]))
            continue;

        U32 id = behind + 1;
        U32 end = tree->nodes[behind]->after;
        U32 count = 0;
        Zero(called, RExC_npar, bool);
        for (;;) {
            while (id < end) {
                const nurex_node *node = tree->nodes[id];
                if (node->kind == NU_ASSERTION
                    || (node->kind == NU_CONDITIONAL
                        && NUREX_REF(node).predicate == NU_DEFINE))
                {
                    id = node->after;
                    continue;
                }
                if (node->kind == NU_CALL) {
                    const U32 target = NUREX_REF(node).target;
                    const U32 group = target ? tree->captures[target].node : 0;
                    if (group < behind && behind < tree->nodes[group]->after)
                        FAIL2("Lookbehind longer than %" UVuf " not implemented",
                              (UV)U8_MAX);
                    if (group < id && id < tree->nodes[group]->after)
                        NUREX_REF(tree->nodes[id]).adds_nothing =
                            S_nurex_self_call_adds_nothing(tree, id, group);
                    if (!called[target]) {
                        called[target] = true;
                        pending[count++] = target;
                    }
                }
                id++;
            }
            if (!count)
                break;
            id = tree->captures[pending[--count]].node;
            end = tree->nodes[id]->after;
        }
    }
    LEAVE;
}

/* Whether the node is a group that is just what is in it. See
 * reg_cut_rule. */
static bool
S_nurex_is_plain_group(const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_IS_PLAIN_GROUP;

    return (node->kind == NU_CHOICE || node->kind == NU_RESET)
        && node->up && !node->quantified && node->first_child
        && node->first_child == node->last_child;
}

/* Keep the record described at reg_cut_rule for the piece 'id' and all
 * that is in it. Returns whether the piece can match text. */
static bool
S_nurex_check_cuts(pTHX_ RExC_state_t *pRExC_state, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_CHECK_CUTS;

    const struct nurex_tree *tree = pRExC_state->nurex;
    const nurex_node *node = tree->nodes[id];
    reg_cut_rule * const cuts = &RExC_cuts;
    U32 gpos_count = cuts->gpos_count;
    U32 call_count = cuts->call_count;
    bool takes_text = false;

    cuts->passes = cuts->accepts = false;
    cut_rule_clear_edges(pRExC_state);
    switch (node->kind) {
        case NU_ANCHOR:
            if (node->op == GPOS)
                cut_rule_gpos(pRExC_state);
            break;
        case NU_BOUNDARY:
            break;
        case NU_VERB:
            if (NUREX_VERB(node) == NU_ACCEPT)
                cuts->accepts = true;
            else if (NUREX_VERB(node) == NU_COMMIT
                     || NUREX_VERB(node) == NU_SKIP)
                cut_rule_cut(pRExC_state, 0);
            break;
        case NU_EVAL:
            if (NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL) {
                takes_text = true;
                cut_rule_deferred(pRExC_state);
            }
            break;
        case NU_CALL:
            takes_text = true;
            cut_rule_call(pRExC_state, (I32)NUREX_REF(node).target);
            break;
        case NU_LITERAL:
            takes_text = NUREX_LITERAL(node).length != 0;
            break;
        case NU_CHOICE:
        case NU_CAPTURE:
        case NU_RESET:
        case NU_ATOMIC:
        case NU_SCRIPT_RUN:
        case NU_ASSERTION:
        case NU_CONDITIONAL: {
            const bool lookaround = node->kind == NU_ASSERTION;
            const bool negative = lookaround
                && (NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKAHEAD
                    || NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKBEHIND);
            const bool conditional = node->kind == NU_CONDITIONAL;
            const bool define = conditional
                             && NUREX_REF(node).predicate == NU_DEFINE;

            U32 arm = id + 1;
            if (conditional) {
                /* This passes over a \G in the condition. */
                arm = nurex_conditional_first_arm(tree->nodes, id);
                if (arm != id + 1)
                    PERL_UNUSED_RESULT(nurex_check_cuts(pRExC_state, id + 1));
            }

            reg_cut_group group;
            cut_rule_group_start(pRExC_state, &group, lookaround || define,
                                 negative || define,
                                 nurex_is_lookbehind(node));
            if (define) {
                /* The groups in it are matched where they are called, and
                 * a cut in one is judged there. */
                gpos_count = cuts->gpos_count;
                call_count = cuts->call_count;
                cuts->text = false;
                cuts->passed = true;
            }
            /* A conditional without a "no" has an empty one. */
            if (conditional && tree->nodes[arm]->after == node->after)
                group.passes = false;

            for (; arm < node->after; arm = tree->nodes[arm]->after) {
                reg_cut_sequence seq = { .only_cuts = true };
                for (U32 child = arm + 1; child < tree->nodes[arm]->after;
                     child = tree->nodes[child]->after)
                {
                    const bool text = nurex_check_cuts(pRExC_state, child);
                    const reg_cut_move move = {
                        .piece = child,
                        .cuts = cut_rule_piece(pRExC_state, &seq, text)
                    };
                    if (move.cuts) {
                        if (!cuts->moves)
                            cuts->moves = newSVpvs_flags("", SVs_TEMP);
                        sv_catpvn_nomg(cuts->moves, (const char *)&move,
                                       sizeof(move));
                    }
                    takes_text |= text;
                }
                cut_rule_sequence_end(pRExC_state, &seq);
                cut_rule_arm_end(pRExC_state, &group);
            }
            cut_rule_group_end(pRExC_state, &group,
                               nurex_is_plain_group(node));
            if (lookaround || define)
                takes_text = false;
            if (define) {
                cuts->gpos_count = gpos_count;
                cuts->call_count = call_count;
            }
            break;
        }
        default:
            takes_text = true;
            break;
    }

    if (node->quantified) {
        cut_rule_quantifier(pRExC_state, gpos_count, call_count, takes_text,
                            node->repeat_min, node->repeat_max);
        if (!node->repeat_max)
            takes_text = false;
    }
    return takes_text;
}

/* Whether every way through 'group' gets to the piece 'id' in it. That is so
 * if it is in the sequence of the group, or in that of a plain or capturing
 * group with one alternative there. */
static bool
S_nurex_in_sequence_of(const struct nurex_tree *tree, U32 id, U32 group)
{
    PERL_ARGS_ASSERT_NUREX_IN_SEQUENCE_OF;

    const nurex_node * const top = tree->nodes[group];
    const nurex_node *node = tree->nodes[id];
    while (!node->quantified) {
        node = node->up;                    /* the alternative it is in */
        if (node->kind != NU_SEQUENCE)
            return false;
        node = node->up;
        if (node == top)
            return top->first_child == top->last_child;
        if (   !nurex_is_plain_group(node)
            && (   node->kind != NU_CAPTURE
                || node->first_child != node->last_child))
            return false;
    }
    return false;
}

/* This is calls_reach_cut() for Nu-regex. */
static bool
S_nurex_calls_reach_cut(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_CALLS_REACH_CUT;

    SV * const calls = RExC_cuts.early_calls;
    if (!calls || !RExC_cuts.seen_cut)
        return false;

    const struct nurex_tree *tree = pRExC_state->nurex;
    /* How a group is called. A closed call is one in a lookbehind or a
     * negative lookaround, and it takes the place of an open one. */
    enum { NOT_CALLED, OPEN_CALL, CLOSED_CALL };
    U8 *called;             /* what was found so far, for each group */
    U32 *pending;           /* the groups still to be searched, each at most
                               once for either kind of call */
    Size_t count = 0;
    bool found = false;
    ENTER;
    Newxz(called, RExC_npar, U8);
    SAVEFREEPV(called);
    Newx(pending, 2 * (Size_t)RExC_npar, U32);
    SAVEFREEPV(pending);

#define ADD_CALL(group, how)                                                \
    STMT_START {                                                            \
        const U32 target_ = (group);                                        \
        const U8 how_ = (how);                                              \
        if (called[target_] < how_) {                                       \
            called[target_] = how_;                                         \
            pending[count++] = target_;                                     \
        }                                                                   \
    } STMT_END

    SV * const closed_calls = RExC_cuts.closed_calls;
    if (closed_calls) {
        const I32 *call = (const I32 *)SvPVX_const(closed_calls);
        const I32 * const last = call + SvCUR(closed_calls) / sizeof(I32);
        while (call < last)
            ADD_CALL((U32)*call++, CLOSED_CALL);
    }
    const I32 *call = (const I32 *)SvPVX_const(calls);
    const I32 * const last = call + SvCUR(calls) / sizeof(I32);
    while (call < last)
        ADD_CALL((U32)*call++, OPEN_CALL);

    while (count && !found) {
        const U32 target = pending[--count];
        const bool closed = called[target] == CLOSED_CALL;
        const U32 group = target ? tree->captures[target].node : 0;
        U32 id = group + 1;
        U32 closed_end = closed ? tree->nodes[group]->after : id;
        while (id < tree->nodes[group]->after) {
            const nurex_node *node = tree->nodes[id];
            if (   !closed && node->kind == NU_ANCHOR && node->op == GPOS
                && nurex_in_sequence_of(tree, id, group))
                break;
            if (   nurex_is_lookbehind(node)
                || (node->kind == NU_ASSERTION
                    && NUREX_ASSERTION(node) == NU_NEGATIVE_LOOKAHEAD))
                closed_end = MAX(closed_end, node->after);
            if (   (node->kind == NU_VERB
                    && (NUREX_VERB(node) == NU_COMMIT
                        || NUREX_VERB(node) == NU_SKIP))
                || (node->kind == NU_EVAL
                    && NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL))
            {
                found = true;
                break;
            }
            if (node->kind == NU_CONDITIONAL
                && NUREX_REF(node).predicate == NU_DEFINE)
            {
                id = node->after;
                continue;
            }
            if (node->kind == NU_CALL)
                ADD_CALL(NUREX_REF(node).target,
                         id < closed_end ? CLOSED_CALL : OPEN_CALL);
            id++;
        }
    }
#undef ADD_CALL
    LEAVE;
    return found;
}

/* Give the leaf 'to' the contents of the leaf 'from'. Its place in the
 * tree stays the same. */
static void
S_nurex_move_leaf(nurex_node *to, const nurex_node *from)
{
    PERL_ARGS_ASSERT_NUREX_MOVE_LEAF;

    assert(!to->first_child && !from->first_child);
    nurex_node moved = *from;
    moved.up = to->up;
    moved.prev = to->prev;
    moved.next = to->next;
    moved.parent = to->parent;
    moved.after = to->after;
    *to = moved;
}

/* Put each cut that is directly before a \G behind it. */
static void
S_nurex_move_cuts(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_MOVE_CUTS;

    const struct nurex_tree *tree = pRExC_state->nurex;
    const reg_cut_rule * const cuts = &RExC_cuts;

    /* The moves are in the order in which the sequences end, so a \G that
     * was moved to the front of an inner one is there for the outer one. */
    const reg_cut_move *move = (const reg_cut_move *)SvPVX_const(cuts->moves);
    const reg_cut_move * const last = move + SvCUR(cuts->moves) / sizeof(*move);
    for (; move < last; move++) {
        /* The \G is the first leaf of the piece, and the cuts are the last
         * leaves before the piece. Only plain groups and their sequences
         * are between them. */
#define IS_PLAIN(node)                                                      \
    (nurex_is_plain_group(node)                                             \
     || ((node)->kind == NU_SEQUENCE && nurex_is_plain_group((node)->up)))
        U32 id = move->piece;
        while (IS_PLAIN(tree->nodes[id]))
            id++;

        nurex_node *node = tree->nodes[id];
        const nurex_node gpos = *node;
        if (gpos.kind != NU_ANCHOR || gpos.op != GPOS)
            FAIL("panic: no \\G after (*COMMIT) or (*SKIP)");

        for (U32 count = move->cuts; count; ) {
            nurex_node * const cut = tree->nodes[--id];
            if (cut->kind == NU_VERB) {
                nurex_move_leaf(node, cut);
                node = cut;
                count--;
            }
            else if (!id || !IS_PLAIN(cut)) {
                FAIL("panic: no (*COMMIT) or (*SKIP) before \\G");
            }
        }
        nurex_move_leaf(node, &gpos);
#undef IS_PLAIN
    }
}

/* Find out whether a (*COMMIT) or (*SKIP) can be reached before a \G, and
 * put each one directly before a \G behind it. See reg_cut_rule. */
static void
S_nurex_apply_cut_rule(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_APPLY_CUT_RULE;

    reg_cut_rule * const cuts = &RExC_cuts;
    PERL_UNUSED_RESULT(nurex_check_cuts(pRExC_state, 0));
    if (!RExC_text_before_gpos)
        return;

    if (cuts->moves)
        nurex_move_cuts(pRExC_state);

    /* A cut that was moved behind the \G in a called group comes after it. */
    cuts->early = cuts->early || nurex_calls_reach_cut(pRExC_state);
}

#include "regcomp_nurex_emit.inc"

/* Core can restart after switching to Unicode rules. Nu-regex can retain
 * its original source and promote already parsed /d nodes. Literals have
 * their new opcodes by now. See S_nurex_normalize_literals(). */
static void
S_nurex_promote_pattern(RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_PROMOTE_PATTERN;

    struct nurex_tree *tree = pRExC_state->nurex;
    if (get_regex_charset(RExC_rx->extflags) == REGEX_DEPENDS_CHARSET)
        set_regex_charset(&RExC_rx->extflags, REGEX_UNICODE_CHARSET);
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *node = tree->nodes[i];
        switch (node->op) {
            case BOUND:   node->op = BOUNDU; break;
            case NBOUND:  node->op = NBOUNDU; break;
            case POSIXD:  node->op = POSIXU; break;
            case NPOSIXD: node->op = NPOSIXU; break;
            case REFF:    node->op = REFFU; break;
            case REFFN:   node->op = REFFUN; break;
            default:
                break;
        }
    }
}

#ifdef DEBUGGING
/* Print the tree as parsed, one node per line with its source span,
 * indented by depth. */
static void
S_nurex_dump_tree(pTHX_ RExC_state_t *pRExC_state, const char *source)
{
    PERL_ARGS_ASSERT_NUREX_DUMP_TREE;

    const struct nurex_tree *tree = pRExC_state->nurex;
    SV *text = sv_newmortal();
    U32 depth = 0;
    re_printf("\nNu-regex AST before literal joining\n"
              "  Node   Source bytes  Pattern\n");
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        re_printf("  #%-5u [%4u,%4u)  ", (unsigned)i,
                  (unsigned)node->start, (unsigned)node->end);
        for (U32 j = 0; j < depth; j++)
            re_printf("| ");
        re_printf("%s", nurex_kind_name(node->kind));
        if (node->kind == NU_LITERAL)
            re_printf(" %s %s", REGNODE_NAME(node->op),
                pv_pretty(text, tree->literals + NUREX_OFFSET(node), NUREX_LITERAL(node).length,
                          64, NULL, NULL, PERL_PV_PRETTY_QUOTE
                          | PERL_PV_PRETTY_ELLIPSES | PERL_PV_ESCAPE_NONASCII
                          | (tree->utf8 ? PERL_PV_ESCAPE_UNI : 0)));
        else if (node->kind == NU_CAPTURE) {
            const nurex_capture *cap = &tree->captures[NUREX_CAPTURE_ID(node)];
            re_printf(" physical=%u logical=%u", (unsigned)NUREX_CAPTURE_ID(node),
                      (unsigned)cap->logical);
            if (cap->name)
                re_printf(" name=%" SVf, SVfARG(cap->name));
        }
        else if (node->kind == NU_CALL || node->kind == NU_BACKREF
                 || (node->kind == NU_CONDITIONAL && NUREX_REF(node).name)) {
            if (NUREX_REF(node).name && node->kind != NU_CALL) {
                SV *ids = nurex_named_captures(pRExC_state, NUREX_REF(node).name);
                const I32 *list = (const I32 *)SvPVX(ids);
                re_printf(" name=%" SVf " physical=", SVfARG(NUREX_REF(node).name));
                for (IV j = 0; j < SvIVX(ids); j++)
                    re_printf("%s%d", j ? "," : "", (int)list[j]);
            }
            else
                re_printf(" target=%u", (unsigned)NUREX_REF(node).target);
        }
        else if (node->kind == NU_ANCHOR || node->kind == NU_BOUNDARY
                 || node->kind == NU_POSIX)
            re_printf(" %s", REGNODE_NAME(node->op));
        else if (node->kind == NU_ASSERTION) {
            static const char * const assertions[] = {
                "", "positive lookahead", "negative lookahead",
                "positive lookbehind", "negative lookbehind"
            };
            re_printf(" %s", assertions[NUREX_ASSERTION(node)]);
        }
        else if (node->kind == NU_CONDITIONAL) {
            static const char * const predicates[] = {
                "capture", "recursion", "recursive call", "DEFINE",
                "assertion", "eval"
            };
            re_printf(" %s", predicates[NUREX_REF(node).predicate]);
            if (NUREX_REF(node).predicate == NU_TEST_CAPTURE
                || NUREX_REF(node).predicate == NU_TEST_RECURSION)
                re_printf(" target=%u", (unsigned)NUREX_REF(node).target);
        }
        else if (node->kind == NU_SET || node->kind == NU_CLASS
                 || node->kind == NU_VERB || node->kind == NU_CODEPOINT
                 || node->kind == NU_LINEBREAK || node->kind == NU_GRAPHEME)
            re_printf(" %s", pv_pretty(text, source + node->start,
                       node->end - node->start, 64, NULL, NULL,
                       PERL_PV_PRETTY_QUOTE | PERL_PV_PRETTY_ELLIPSES
                       | PERL_PV_ESCAPE_NONASCII
                       | (tree->source_utf8 ? PERL_PV_ESCAPE_UNI : 0)));
        if (node->quantified) {
            re_printf(" repeat={%u,", (unsigned)node->repeat_min);
            if (node->repeat_max != REG_INFTY)
                re_printf("%u", (unsigned)node->repeat_max);
            re_printf("}%s", node->quantifier_mode == NU_LAZY ? " lazy"
                           : node->quantifier_mode == NU_POSSESSIVE ? " possessive" : "");
        }
        re_printf("\n");
        if (node->after > i + 1)
            depth++;
        else {
            for (U32 p = i; p && tree->nodes[tree->nodes[p]->parent]->after == i + 1;
                 p = tree->nodes[p]->parent)
                depth--;
        }
    }
}
#endif

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
/* Some rewrite passes edit the links while keeping the old preorder
 * index for their operands. Walk the links to see the current tree.
 *
 * A rewrite changes a few rows of a tree that can have hundreds, and a
 * pattern can take hundreds of rewrites. Each snapshot is therefore
 * sent as its difference from the one before: KEEP counts the leading
 * rows that are the same, TAIL the trailing ones, and only the rows
 * between them are spelled out. */
static void
S_nurex_record_ast(pTHX_ const struct nurex_tree *tree, const char *stage)
{
    const nurex_node *node = tree->root;
    const bool parsed = strEQ(stage, "Parsed");
    U32 depth = 0;
    AV *const rows = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    AV *const before = tree->ast_rows;

    for (U32 shown = 0; node && shown < 256; shown++) {
        SV *const row = newSVpvs("");
        av_push(rows, row);
        Perl_sv_catpvf(aTHX_ row, "REDEBUG AST NODE %u %u %u %u ",
                       (unsigned)node->origin, (unsigned)node->start,
                       (unsigned)node->end, (unsigned)depth);
        S_nurex_ast_row(aTHX_ tree, node, parsed, row);
        sv_catpvs(row, "\n");
        SV **const source = tree->source_parts
            ? av_fetch(tree->source_parts, node->origin, 0) : NULL;
        if (source) {
            STRLEN len;
            const char *const parts = SvPV(*source, len);
            /* The tree and transport both keep half-open byte ranges.
             * Bound unusually large joined spellings per row as well. */
            for (STRLEN i = 0; i < len && i < 16 * 2 * sizeof(U32); i += 2 * sizeof(U32)) {
                U32 pair[2];
                Copy(parts + i, pair, sizeof(pair), char);
                Perl_sv_catpvf(aTHX_ row, "REDEBUG AST RANGE %u %u\n",
                               (unsigned)pair[0], (unsigned)pair[1]);
            }
        }
        if (node->first_child) {
            node = node->first_child;
            depth++;
        }
        else {
            while (node->up && !node->next) {
                node = node->up;
                depth--;
            }
            node = node->next;
        }
    }

    const SSize_t count = av_count(rows);
    const SSize_t old_count = before ? av_count(before) : 0;
    SSize_t keep = 0;
    while (keep < count && keep < old_count
           && sv_eq(*av_fetch(rows, keep, 0), *av_fetch(before, keep, 0)))
        keep++;
    SSize_t tail = 0;
    while (tail < count - keep && tail < old_count - keep
           && sv_eq(*av_fetch(rows, count - 1 - tail, 0),
                    *av_fetch(before, old_count - 1 - tail, 0)))
        tail++;

    re_printf("\nREDEBUG AST BEGIN %s\n", stage);
    if (keep)
        re_printf("REDEBUG AST KEEP %u\n", (unsigned)keep);
    for (SSize_t i = keep; i < count - tail; i++)
        re_printf("%" SVf, SVfARG(*av_fetch(rows, i, 0)));
    if (tail)
        re_printf("REDEBUG AST TAIL %u\n", (unsigned)tail);
    if (node)
        re_printf("REDEBUG AST TRUNCATED\n");
    re_printf("REDEBUG AST END\n");

    if (before) {
        av_clear(before);
        for (SSize_t i = 0; i < count; i++)
            av_push(before, SvREFCNT_inc_simple_NN(*av_fetch(rows, i, 0)));
    }
}
#endif

/* A class read before the pattern became UTF-8 or changed from /d to /u.
 * Select the exact form against the resolved Unicode set, with the flags
 * in effect at the class. A byte EXACTF can have recorded an unfolded
 * source character where the matcher needs a folded code point. */
static void
S_nurex_upgrade_class(pTHX_ RExC_state_t *pRExC_state, nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_UPGRADE_CLASS;

    resolved_regclass *resolved = &pRExC_state->nurex->classes[NUREX_SET_ID(node)];
    if (resolved->depends) {
        if (resolved->utf8_only) {
            SV *set = NULL;
            invlist_union_(resolved->codepoints, resolved->utf8_only, &set);
            SAVEFREESV(set);
            resolved->codepoints = set;
            resolved->utf8_only = NULL;
        }
        resolved->flags &= ~ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared;
        resolved->depends = false;
    }

    const U32 saved_flags = RExC_flags;
    RExC_flags = NUREX_TEXT(node).class_flags;
    if (DEPENDS_SEMANTICS)
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
    UV value;
    /* A scoped extended set still matches only its single-letter members
     * after promotion. See S_nurex_save_class_set(). */
    U8 op = node->written_class && node->fold_classes && !LOC && !ASCII_FOLD_RESTRICTED
            ? END : nurex_select_exact_set(pRExC_state, resolved, &value);
    if (op != END && node->written_class && isEXACTFish(op))
        op = END;
    RExC_flags = saved_flags;

    node->kind = op == END ? NU_SET : NU_LITERAL;
    node->op = op;
    if (op != END)
        NUREX_TEXT(node).codepoint = value;
}

/* Normalize literals in preorder so adjacent atoms still occupy adjacent
 * bytes. A tree with only text literals needs no new pool, unless a class
 * can become a literal here.
 *
 * A literal under /d gets its Unicode opcode here if the pattern asks for
 * Unicode rules, before it is folded. The sharp s is then stored as the
 * "ss" that it folds to, as in a pattern under /u from the start. */
static void
S_nurex_normalize_literals(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_NORMALIZE_LITERALS;

    struct nurex_tree *tree = pRExC_state->nurex;
    const char * const raw = tree->literals;
    const bool upgraded = tree->utf8 && !tree->source_utf8;
    const bool promoted = upgraded || tree->promote_unicode;
    const bool repack = tree->has_literal_points || promoted;
    if (promoted && DEPENDS_SEMANTICS)
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
    if (repack) {
        Newx(tree->literals, tree->literal_capacity, char);
        SAVEFREEPV(tree->literals);
        tree->used = 0;
    }

    for (U32 id = 0; id < tree->count; id++) {
        nurex_node *node = tree->nodes[id];
        if (promoted) {
            if (node->literal_form == NU_LITERAL_CLASS
                && (upgraded || get_regex_charset(NUREX_TEXT(node).class_flags)
                                == REGEX_DEPENDS_CHARSET))
                nurex_upgrade_class(pRExC_state, node);
            else if (node->kind == NU_EVAL && NUREX_EVAL(node).mode == NU_DYNAMIC_EVAL
                     && get_regex_charset(NUREX_EVAL(node).flags) == REGEX_DEPENDS_CHARSET)
                set_regex_charset(&NUREX_EVAL(node).flags, REGEX_UNICODE_CHARSET);
        }
        if (node->kind != NU_LITERAL)
            continue;

        if (promoted && node->op == EXACTF)
            node->op = EXACTFU;
        if (promoted && node->op == EXACTFS
            && node->fold_charset == REGEX_DEPENDS_CHARSET)
            node->fold_charset = REGEX_UNICODE_CHARSET;
        if (!tree->utf8 && node->literal_form == NU_LITERAL_POINT
            && NUREX_TEXT(node).codepoint > U8_MAX)
        {
            node->kind = NU_CODEPOINT;
            node->op = node->op == EXACTL ? ANYOFL : ANYOF;
            continue;
        }

        tree->features.literals++;
        U8 bytes[UTF8_MAXBYTES_CASE + 1];
        const char *text = (const char *)bytes;
        U16 len;
        if (node->literal_form == NU_LITERAL_BYTES) {
            /* The lexer sends non-invariant characters to the code
             * point path, so these runs already have the right bytes. */
            text = raw + NUREX_OFFSET(node);
            len = (U16)NUREX_LITERAL(node).length;
            assert(!upgraded || !variant_under_utf8_count((const U8 *)text,
                                                          (const U8 *)text + len));
        }
        else if (node->literal_form == NU_LITERAL_FOLD && node->op != EXACTFS) {
            len = nurex_encode_folded_point(NUREX_TEXT(node).codepoint, tree->utf8,
                                            bytes, &node->op);
        }
        else {
            bytes[0] = (U8)NUREX_TEXT(node).codepoint;
            len = tree->utf8 ? (U16)(uv_to_utf8(bytes, NUREX_TEXT(node).codepoint) - bytes)
                             : 1;
        }

        if (repack) {
            NUREX_OFFSET(node) = nurex_literal_space(pRExC_state, len);
            Copy(text, tree->literals + NUREX_OFFSET(node), len, char);
        }
        NUREX_LITERAL(node).length = NUREX_LITERAL(node).match_length = len;

        /* EXACTFLU8 folds are fixed before execution. */
        if (node->op == EXACTFS) {
            if (node->fold_charset == REGEX_LOCALE_CHARSET)
                RExC_contains_locale = true;
            else {
                const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
                const U8 *end = p + len;
                for (; p < end; p += tree->utf8 ? UTF8SKIP(p) : 1)
                    if (nurex_in_fold(tree, p, end))
                        break;
                if (p == end)
                    node->op = EXACT_NF;
            }
        }
        else if (node->op == EXACTFL)
            RExC_contains_locale = true;
        else if (isEXACTFish(node->op) && node->op != EXACTFLU8) {
            tree->features.folds = true;
            char * const normalized = tree->literals + NUREX_OFFSET(node);
            for (U16 i = 0; i < len; i++)
                normalized[i] = toLOWER_A(UCHARAT(normalized + i));
            /* The Unicode byte matcher must allow a sharp s for "ss". */
            if (!tree->utf8 && node->op == EXACTFU
                && nurex_contains_ss(normalized, len))
                node->op = EXACTFUP;
        }
    }
}

/* Publish a UTF-8 copy for the regexp and its embedded code blocks.
 * Tree offsets still refer to the original source. */
static void
S_nurex_upgrade_pattern(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_UPGRADE_PATTERN;

    char *pattern = RExC_precomp;
    STRLEN len = RExC_precomp_end - pattern;
    assert(!UTF && RExC_parse == RExC_end);
    S_upgrade_parsed_pattern(aTHX_ pRExC_state, &pattern, &len);
    RExC_start = RExC_precomp = pattern;
    RExC_copy_start_in_constructed = RExC_copy_start_in_input = pattern;
    RExC_precomp_end = RExC_end = pattern + len;
    RExC_parse_set(RExC_end);
    struct nurex_tree *tree = pRExC_state->nurex;
    tree->utf8 = true;

    /* The old compiler restarts with a UTF-8 pattern. Publish the names
     * read before the wide escape in the same encoding. */
    if (RExC_paren_names) {
        HV *const names = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
        HE *entry;
        hv_iterinit(RExC_paren_names);
        while ((entry = hv_iternext(RExC_paren_names))) {
            SV *const name = hv_iterkeysv(entry);
            sv_utf8_upgrade(name);
            (void)hv_store_ent(names, name, SvREFCNT_inc_NN(HeVAL(entry)), 0);
        }
        RExC_paren_names = names;
    }

    /* Verb arguments are byte strings in the published encoding.
     * Keep $REGMARK identical to a pattern supplied as UTF-8. */
    if (RExC_seen & REG_VERBARG_SEEN) {
        for (U32 i = 0; i < tree->count; i++) {
            const nurex_node *node = tree->nodes[i];
            if (node->kind == NU_VERB && NUREX_LABEL(node))
                sv_utf8_encode(NUREX_LABEL(node));
        }
    }
}

/* The initial cache lookup compares bytes. Only after parsing do we
 * know whether a byte pattern needs a UTF-8 program. An ignored comment
 * may contain invalid UTF-8, so check the old pattern before comparing. */
static bool
S_nurex_reuse_upgraded(pTHX_ const RExC_state_t *pRExC_state, REGEXP *old_re)
{
    PERL_ARGS_ASSERT_NUREX_REUSE_UPGRADED;

    return pRExC_state->nurex->need_utf8 && RX_UTF8(old_re)
        && is_utf8_string((const U8 *)RX_PRECOMP(old_re), RX_PRELEN(old_re))
        && bytes_cmp_utf8((const U8 *)RExC_precomp, RExC_precomp_end - RExC_precomp,
                          (const U8 *)RX_PRECOMP(old_re), RX_PRELEN(old_re)) == 0;
}

/* Everything after parsing, in order. The steps before the rewrite
 * settle facts that parsing could not know until it had seen the whole
 * pattern: how captures are numbered and named, what each reference
 * means, whether the program must be UTF-8, and whether /d classes
 * follow Unicode rules. Once references are bound, only rewriting can
 * change node indices. Both analysis and emission use the final tree.
 * re::optimize stops after the rewrite, having printed the tree. */
static void
S_nurex_compile_tree(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NUREX_COMPILE_TREE;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    struct nurex_tree *tree = pRExC_state->nurex;
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (RE_DEBUG_FLAG(RE_DEBUG_EXTRA_AST)) {
        tree->debug_ast = S_nurex_record_ast;
        tree->ast_rows = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    }
#endif
    NUREX_AST(tree, "Parsed");
    nurex_index_captures(pRExC_state);
    if (tree->need_utf8)
        nurex_upgrade_pattern(pRExC_state);
    if (tree->features.references)
        nurex_bind_references(pRExC_state);
    if (tree->features.calls && tree->features.assertions
        && ckWARN(WARN_REGEXP))
    {
        nurex_note_group_uses(pRExC_state);
        warn_ignored_keeps(pRExC_state);
    }
    if (tree->features.calls && tree->features.assertions) {
        U32 end = 0;    /* of the lookarounds that began before 'id' */
        for (U32 id = 0; id < tree->count; id++) {
            const nurex_node *node = tree->nodes[id];
            if (node->kind == NU_ASSERTION)
                end = MAX(end, node->after);
            else if (node->kind == NU_CALL && id < end) {
                tree->features.lookaround_calls = true;
                RExC_seen |= REG_LOOKAROUND_CALL_SEEN;
                break;
            }
        }
    }
    if (tree->features.calls && (RExC_seen & REG_LOOKBEHIND_SEEN))
        nurex_check_lookbehind_calls(pRExC_state);
    nurex_normalize_literals(pRExC_state);
    if (tree->promote_unicode)
        nurex_promote_pattern(pRExC_state);
    NUREX_AST(tree, "Resolve captures and normalize literals");

    DEBUG_r({
        if (DEBUG_v_TEST || RE_DEBUG_FLAG(RE_DEBUG_COMPILE_PARSE
                                         | RE_DEBUG_EXTRA_DUMP_PRE_OPTIMIZE))
            nurex_dump_tree(pRExC_state, tree->source);
    });

    /* A (??{...}) counts as a reference */
    if ((RExC_seen & REG_GPOS_SEEN)
        && ((RExC_seen & REG_VERBARG_SEEN) || tree->features.references))
    {
        nurex_apply_cut_rule(pRExC_state);
    }

    /* Analysis needs the final preorder index after structural rewrites. */
#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
    if (RE_DEBUG_FLAG(RE_DEBUG_EXTRA_RECORD)) {
        tree->source_parts = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        tree->debug_rewrite_count = tree->count;
        Newxz(tree->debug_rewrites, tree->debug_rewrite_count, struct nurex_debug_rewrite);
        SAVEFREEPV(tree->debug_rewrites);
        tree->rewrite_text = sv_2mortal(newSV(0));
        tree->pretty_text = sv_2mortal(newSV(0));
    }
#endif
    nurex_rewrite(pRExC_state);
    NUREX_AST(tree, "Optimized");
#ifdef PERL_IN_XSUB_RE
    if (tree->output)
        return;
#endif
    nurex_analyze(pRExC_state);

    nurex_emit_program(pRExC_state);
    RExC_total_parens = RExC_npar;
    RExC_logical_total_parens = RExC_logical_npar;
}

#ifdef PERL_IN_XSUB_RE
/* re::optimize takes one string. No OP tree, code blocks, cache lookup
 * or runtime compilation of Perl source participate in this entry point.
 * Shared token readers still expect a regexp for flags and capture names.
 * The save stack owns it even on the successful path. */
EXTERN_C void my_nurex_optimize(pTHX_ SV *pattern, SV *output);

void
my_nurex_optimize(pTHX_ SV *pattern, SV *output)
{
    STRLEN len;
    char *source = SvPV(pattern, len);
    RExC_state_t *pRExC_state;

    ENTER;
    Newxz(pRExC_state, 1, RExC_state_t);
    SAVE_FREE_REXC_STATE(pRExC_state);
    /* The extension normally defaults to dumping every program. */
    sv_setiv(save_scalar(gv_fetchpvs(RE_DEBUG_FLAGS, GV_ADD, SVt_PV)), 0);
    RExC_mysv1 = sv_newmortal();
    RExC_mysv2 = sv_newmortal();
    RExC_rx_sv = (REGEXP *)newSV_type(SVt_REGEXP);
    RExC_rx = ReANY(RExC_rx_sv);
    RExC_rx->engine = &my_nurex_reg_engine;
    RExC_i_is_simple = hv_existss(PL_modglobal, "Perl::fold_ii");
    RExC_utf8 = RExC_orig_utf8 = cBOOL(SvUTF8(pattern));
    if (UTF) {
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
        RExC_uni_semantics = true;
    }
    RExC_rx->extflags = RExC_flags;
    RExC_start = RExC_copy_start_in_constructed = RExC_copy_start_in_input
               = RExC_precomp = source;
    RExC_precomp_end = RExC_end = source + len;
    RExC_parse_set(source);
    RExC_npar = RExC_logical_npar = 1;
    RExC_seen_zerolen = *source == '^' ? -1 : 0;
    /* Shared class readers return the current offset on success even
     * when they only build a set. Zero signals a parse failure. */
    RExC_emit = NODE_STEP_REGNODE;
    nurex_parse(pRExC_state, output);
    nurex_compile_tree(pRExC_state);
    LEAVE;
}
#endif
