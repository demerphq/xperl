/* Plan required words, alternatives and starting positions from node widths. */

/* A required node is visited on every successful path. Its offset is the
 * character range at which its first iteration can start. Keep these facts
 * independent of the search strategies that use them. */
struct nurex_position {
    nurex_width offset;
    U32 repeat_end;      /* A literal span cannot cross a loop exit. */
    bool required;
    bool tail;
};

static void
S_nurex_positions(const struct nurex_tree *tree, const nurex_width_entry *widths,
                  nurex_position *positions)
{
    PERL_ARGS_ASSERT_NUREX_POSITIONS;

    positions[0].required = TRUE;
    for (U32 id = 0; id < tree->count; id++) {
        const nurex_node *node = tree->nodes[id];
        if (id + 1 == node->after)
            continue;
        /* Arms share a starting offset. Only a sole arm is required,
         * and assertion and conditional bodies have their own paths. */
        const bool sequence = node->kind == NU_SEQUENCE;
        const bool required = positions[id].required
            && (sequence || (node->kind != NU_ASSERTION
                             && node->kind != NU_CONDITIONAL
                             && tree->nodes[id + 1]->after == node->after));
        nurex_width offset = positions[id].offset;
        for (U32 child = id + 1; child < node->after;
             child = tree->nodes[child]->after)
        {
            const nurex_node *part = tree->nodes[child];
            positions[child].offset = offset;
            positions[child].repeat_end = node->quantified
                                         ? node->after : positions[id].repeat_end;
            positions[child].required = required && part->repeat_min
                                      && part->repeat_min <= part->repeat_max;
            if (!sequence)
                continue;
            const nurex_width width = nurex_quantified_width(
                                              part, widths[child].body, FALSE);
            offset.min += MIN(width.min, OPTIMIZE_INFTY - offset.min);
            offset.max += MIN(width.max, OPTIMIZE_INFTY - offset.max);
        }
    }
}

/* A required \G at a fixed character offset determines the only start.
 * In an alternative, the executor may need to back up that far but must
 * still try later starts. A variable prefix needs the full search range. */
static void
S_nurex_plan_gpos(struct nurex_tree *tree, const nurex_position *pos)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_GPOS;

    nurex_search_plan *plan = &tree->search;
    bool floating = FALSE;
    bool can_accept = FALSE;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if (node->kind == NU_VERB && node->value == NU_ACCEPT)
            can_accept = TRUE;
        if (node->kind != NU_ANCHOR || node->op != GPOS)
            continue;
        const nurex_width offset = pos[i].offset;
        if (offset.min != offset.max || offset.max == OPTIMIZE_INFTY)
            floating = TRUE;
        else if (pos[i].required && !can_accept) {
            plan->anchors |= PREGf_ANCH_GPOS;
            plan->gofs = offset.min;
            return;
        }
        else
            plan->gofs = MAX(plan->gofs, (STRLEN)offset.min);
    }
    if (floating) {
        plan->anchors |= PREGf_GPOS_FLOAT;
        plan->gofs = 0;
    }
}

static U32
S_nurex_start_anchors(const struct nurex_tree *tree, const nurex_position *pos)
{
    PERL_ARGS_ASSERT_NUREX_START_ANCHORS;

    U32 anchors = 0;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if (node->kind != NU_ANCHOR || !pos[i].required || pos[i].offset.max)
            continue;
        if (node->op == SBOL)
            anchors |= PREGf_ANCH_SBOL;
        else if (node->op == MBOL)
            anchors |= PREGf_ANCH_MBOL;
    }
    return anchors;
}

/* A literal immediately before a single-line end anchor must end at the
 * subject end or before its final newline. Ordinary code blocks consume
 * nothing. Stay within one sequence and keep the first iteration of a
 * repeated literal distinct from the last. */
static void
S_nurex_mark_tails(const struct nurex_tree *tree, nurex_position *pos)
{
    PERL_ARGS_ASSERT_NUREX_MARK_TAILS;

    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if (!pos[i].required || node->kind != NU_LITERAL || node->repeat_max != 1)
            continue;
        const U32 end = tree->nodes[node->parent]->after;
        U32 next = node->after;
        while (next < end && tree->nodes[next]->kind == NU_EVAL
               && tree->nodes[next]->eval_mode != NU_DYNAMIC_EVAL)
            next = tree->nodes[next]->after;
        if (next < end && pos[next].required
            && tree->nodes[next]->kind == NU_ANCHOR
            && (tree->nodes[next]->op == SEOL || tree->nodes[next]->op == EOS))
            pos[i].tail = TRUE;
    }
}

static void
S_nurex_choose_literals(const struct nurex_tree *tree,
                        const nurex_position *pos,
                        const nurex_width_entry *widths,
                        nurex_literal_check *checks)
{
    PERL_ARGS_ASSERT_NUREX_CHOOSE_LITERALS;

    /* The search string may span a zero-width code block. Keep the
     * emitted literals separate so the block still runs at its original
     * position when the search succeeds. */
    nurex_literal_check span = { 0 };
    for (U32 i = 0; i < tree->search.prefix_end; i++) {
        const nurex_node *node = tree->nodes[i];
        /* A group boundary does not interrupt a required substring.
         * Its captures still need to run in the emitted program. */
        if (pos[i].required && !node->quantified
            && (node->kind == NU_SEQUENCE || node->kind == NU_CHOICE
                || node->kind == NU_CAPTURE || node->kind == NU_RESET
                || (node->kind == NU_EVAL && node->eval_mode != NU_DYNAMIC_EVAL)))
            continue;
        /* EXACTL compares the same text as EXACT. Keep the emitted
         * instruction for its runtime locale checks. */
        if (!pos[i].required || node->kind != NU_LITERAL
            || (!IS_EXACT_OR_NF(node->op) && node->op != EXACTL))
        {
            span.id = 0;
            continue;
        }
        if (!span.id || node->quantified
            || pos[span.id].repeat_end != pos[i].repeat_end
            || tree->nodes[span.id]->value + span.bytes != node->value)
        {
            if (!node->match_length)
                continue;
            span.id = i;
            span.offset = pos[i].offset;
            span.chars = span.bytes = 0;
        }
        span.bytes += node->match_length;
        span.chars += widths[i].body.min;
        span.tail = pos[i].tail;
        nurex_literal_check *check = &checks[span.offset.min != span.offset.max];
        if (span.chars > check->chars
            || (span.chars && span.chars == check->chars && span.tail && !check->tail))
            *check = span;
        if (node->quantified)
            span.id = 0;
    }
}

/* Keep the VM word intact while searching for its non-folding parts.
 * In /ss---abc/iu the hyphens start one or two characters into the word,
 * depending on whether the first two letters match a sharp s. */
static void
S_nurex_fold_checks(pTHX_ struct nurex_tree *tree, const nurex_position *pos)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_CHECKS;

    for (U32 i = 0; i < tree->search.prefix_end; i++) {
        const nurex_node *word = tree->nodes[i];
        if (!pos[i].required || word->kind != NU_LITERAL || !word->match_length
            || !isEXACTFish(word->op) || word->op == EXACTFL || word->op == EXACTFLU8)
            continue;

        const U8 *text = (const U8 *)tree->literals + word->value;
        const U8 *end = text + word->match_length;
        const U8 *p = text;
        nurex_width offset = pos[i].offset;
        while (p < end) {
            const U8 *fold = p;
            while (p < end && nurex_in_fold(tree, p, end))
                p += tree->utf8 ? UTF8SKIP(p) : 1;
            if (p == end)
                break;
            if (p != fold) {
                nurex_node part = *word;
                part.value += fold - text;
                part.match_length = p - fold;
                const nurex_width width = nurex_literal_width(tree, &part);
                offset.min += MIN(width.min, OPTIMIZE_INFTY - offset.min);
                offset.max += MIN(width.max, OPTIMIZE_INFTY - offset.max);
            }
            const U8 *start = p;
            SSize_t chars = 0;
            do {
                p += tree->utf8 ? UTF8SKIP(p) : 1;
                chars++;
            } while (p < end && !nurex_in_fold(tree, p, end));

            nurex_literal_check *check = &tree->search.checks[offset.min != offset.max];
            if (chars > check->chars) {
                *check = (nurex_literal_check) {
                    .id = i, .skip = start - text, .bytes = p - start,
                    .chars = chars, .offset = offset, .tail = p == end && pos[i].tail
                };
            }
            offset.min += MIN(chars, OPTIMIZE_INFTY - offset.min);
            offset.max += MIN(chars, OPTIMIZE_INFTY - offset.max);
        }
    }
}

/* Without a required literal, a variable-width prefix before the end
 * anchor still bounds the search. The VM represents this as a floating
 * empty string with a tail check. For \z the VM must still rule out a
 * final newline after the check succeeds. */
static void
S_nurex_plan_end(const struct nurex_tree *tree, const nurex_position *pos,
                 nurex_literal_check *checks)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_END;

    if (checks[0].id || checks[1].id)
        return;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if (node->kind == NU_ANCHOR && (node->op == SEOL || node->op == EOS)
            && pos[i].required && pos[i].offset.min < pos[i].offset.max)
        {
            checks[1].id = i;
            checks[1].offset = pos[i].offset;
            checks[1].tail = TRUE;
            return;
        }
    }
}

/* Keep the arms in source order. The sequence nodes own their capture
 * bounds and continuations even when several words share a prefix. */
static nurex_alternatives
S_nurex_collect_alternatives(nurex_node * const *nodes, U32 id)
{
    PERL_ARGS_ASSERT_NUREX_COLLECT_ALTERNATIVES;

    nurex_alternatives group = {
        .first = id + 1, .after = nodes[id]->after,
        .words_only = TRUE, .all_prefixed = TRUE
    };
    for (U32 i = group.first; i < group.after; i = nodes[i]->after) {
        const U32 leaf = nurex_leaf_arm(nodes, i, group.after);
        if (leaf != i) {
            group.nested = TRUE;
            i = leaf;
        }
        const nurex_arm arm = nurex_arm_prefix(nodes, i);
        group.count++;
        if (i + 1 == nodes[i]->after) {
            group.has_empty = TRUE;
            continue;
        }
        if (arm.prefix)
            group.octets += nodes[arm.prefix]->match_length;
        else
            group.all_prefixed = FALSE;
        if (!arm.prefix || arm.continuation != nodes[i]->after)
            group.words_only = FALSE;
    }
    return group;
}

/* Each trie has one folding policy. Examine the joined words so a fold
 * spanning adjacent source atoms still uses that policy. */
static U16
S_nurex_trie_type(const struct nurex_tree *tree, const nurex_alternatives *group)
{
    PERL_ARGS_ASSERT_NUREX_TRIE_TYPE;

    nurex_node * const *nodes = tree->nodes;
    U16 type = 0;
    for (U32 i = nurex_leaf_arm(nodes, group->first, group->after);
         i < group->after; i = nurex_next_arm(nodes, i, group->after, group->nested))
    {
        if (i + 1 == nodes[i]->after)
            continue;
        const nurex_node *word = tree->nodes[i + 1];
        const U16 family = nurex_trie_word_type(tree, word);
        if (!family)
            return 0;
        type = type ? TRIE_COMPATIBLE_TYPE(type, family) : family;
        if (!type)
            return 0;
    }
    return TRIE_FINAL_TYPE(type);
}

/* Distinct one-byte words have no second successful arm at the same
 * position. Duplicate words must retain their backtracking order. */
static SV *
S_nurex_word_set(pTHX_ const struct nurex_tree *tree,
                 const nurex_alternatives *group)
{
    PERL_ARGS_ASSERT_NUREX_WORD_SET;

    if (group->octets != group->count || group->count > NUM_ANYOF_CODE_POINTS)
        return NULL;
    nurex_node * const *nodes = tree->nodes;
    SV *set = new_invlist_(group->count);
    SAVEFREESV(set);
    for (U32 i = nurex_leaf_arm(nodes, group->first, group->after);
         i < group->after; i = nurex_next_arm(nodes, i, group->after, group->nested))
    {
        const nurex_node *word = tree->nodes[i + 1];
        const U8 ch = UCHARAT(tree->literals + word->value);
        if (invlist_contains_cp_(set, ch))
            return NULL;
        set = add_cp_to_invlist(set, ch);
    }
    /* A generic bitmap can cost more to scan than a trie. Prefer the
     * class only when the matcher can use a mask on invariant bytes. */
    struct regnode_1 mask;
    return optimize_invariant_class(set, (regnode *)&mask) == END ? NULL : set;
}

/* The trie builder can extract the entire common word as one EXACT.
 * Identical alternatives must still retry a failing continuation. */
static bool
S_nurex_identical_words(const struct nurex_tree *tree,
                        const nurex_alternatives *group, U16 type)
{
    PERL_ARGS_ASSERT_NUREX_IDENTICAL_WORDS;

    nurex_node * const *nodes = tree->nodes;
    const U32 arm = nurex_leaf_arm(nodes, group->first, group->after);
    const nurex_node *first = nodes[arm + 1];
    if (type && first->op != type)
        return false;
    for (U32 i = nurex_next_arm(nodes, arm, group->after, group->nested);
         i < group->after; i = nurex_next_arm(nodes, i, group->after, group->nested))
    {
        const nurex_node *word = nodes[i + 1];
        if ((type && word->op != type)
            || word->match_length != first->match_length
            || memNE(tree->literals + first->value, tree->literals + word->value,
                     first->match_length))
            return FALSE;
    }
    return TRUE;
}

static void
S_nurex_plan_alternatives(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_ALTERNATIVES;

    U32 count = 0;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if ((node->kind == NU_CHOICE || node->kind == NU_CAPTURE
             || node->kind == NU_RESET)
            && tree->nodes[i + 1]->after < node->after)
            tree->analysis[i].alternatives = ++count;
    }
    if (!count)
        return;

    Newxz(tree->choices, count + 1, nurex_choice_plan);
    SAVEFREEPV(tree->choices);
    SV *limit = NULL;
    for (U32 i = 0; i < tree->count; i++) {
        const U32 index = tree->analysis[i].alternatives;
        if (!index)
            continue;
        nurex_choice_plan *plan = &tree->choices[index];
        plan->group = nurex_collect_alternatives(tree->nodes, i);
        /* Only combine nested words. A retry into a continuation can
         * observe the original branch scope through a control verb. */
        if (!plan->group.all_prefixed
            || ((plan->group.nested || plan->group.has_empty)
                && !plan->group.words_only))
            continue;
        /* Whole-pattern locale words that fold to the same value have
         * no continuation to retry. Keep one EXACTFLU8 so the start-class
         * scan performs the same locale check as the matching node. */
        if (!i && plan->group.words_only && !plan->group.nested
            && !plan->group.has_empty
            && nurex_identical_words(tree, &plan->group, EXACTFLU8))
        {
            plan->method = NU_SINGLE_WORD;
            plan->literal_type = EXACTFLU8;
            continue;
        }
        plan->literal_type = nurex_trie_type(tree, &plan->group);
        if (!plan->literal_type)
            continue;
        if (plan->group.words_only && !plan->group.has_empty) {
            if (nurex_identical_words(tree, &plan->group, 0))
                continue;
            if (plan->literal_type == EXACT)
                plan->set = nurex_word_set(tree, &plan->group);
        }
        if (plan->set)
            plan->method = NU_WORD_SET;
        else {
#ifdef NOJUMPTRIE
            if (!plan->group.words_only)
                continue;
#endif
            if (!PERL_ENABLE_TRIE_OPTIMISATION || plan->group.count > U16_MAX)
                continue;
            if (!limit) {
                limit = get_sv(RE_TRIE_MAXBUF_NAME, GV_ADD);
                if (!SvIOK(limit))
                    sv_setiv(limit, RE_TRIE_MAXBUF_INIT);
            }
            if (SvIV(limit) < 0)
                continue;
            plan->method = plan->group.words_only ? NU_WORD_TRIE : NU_JUMP_TRIE;
        }
        if (plan->group.nested) {
            /* The outer plan owns these words, including their diagnostics. */
            for (U32 j = i + 1; j < plan->group.after; j++)
                tree->analysis[j].alternatives = 0;
            i = plan->group.after - 1;
        }
    }
}

/* THEN retries the next arm of the innermost enclosing alternation.
 * A trie retry does not provide that branch backtracking frame. */
static void
S_nurex_keep_then_branches(struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_KEEP_THEN_BRANCHES;

    nurex_node * const *nodes = tree->nodes;
    for (U32 i = 0; i < tree->count; i++) {
        if (nodes[i]->kind != NU_VERB || nodes[i]->value != NU_THEN)
            continue;
        U32 parent = nodes[i]->parent;
        while (parent && !tree->analysis[parent].alternatives)
            parent = nodes[parent]->parent;
        const U32 choice = tree->analysis[parent].alternatives;
        if (choice)
            tree->choices[choice].method = NU_BRANCHES;
    }
}

/* A cut can prevent a later start from matching. ACCEPT can bypass
 * the rest of a sequence. In either case, required text before the
 * first verb still has to match for execution to reach that verb.
 * Stop at an earlier mark too, so a failed match can report its label. */
static U32
S_nurex_search_prefix(const struct nurex_tree *tree, const nurex_width_entry *widths,
                      bool has_verbs)
{
    PERL_ARGS_ASSERT_NUREX_SEARCH_PREFIX;

    U32 first_verb = tree->count;
    bool cut = FALSE;
    for (U32 i = 0; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        /* Normal execution skips definitions and zero-count bodies.
         * A call into either still stops the scan at the call site. */
        if (!node->repeat_max
            || (node->kind == NU_CONDITIONAL && node->predicate == NU_DEFINE))
        {
            i = node->after - 1;
            continue;
        }
        if (node->kind == NU_VERB) {
            if (first_verb == tree->count)
                first_verb = i;
            if (node->value != NU_MARK && node->value != NU_FAIL
                && node->value != NU_PRUNE)
                cut = TRUE;
        }
        /* A call can transfer control to a verb outside this sequence. */
        if (node->kind == NU_CALL
            && (!node->target || widths[i].body.max == OPTIMIZE_INFTY
                || has_verbs))
            return MIN(first_verb, i);
        if (node->kind == NU_EVAL && node->eval_mode == NU_DYNAMIC_EVAL)
            return 0;
    }
    return cut ? first_verb : tree->count;
}

/* A fixed substring can answer the whole match only if the program
 * has no other obligations, including zero-width tests and captures. */
static bool
S_nurex_literal_only(const struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_LITERAL_ONLY;

    const nurex_literal_check *fixed = &tree->search.checks[0];
    if (!fixed->id)
        return FALSE;
    const U32 choice = tree->analysis[0].alternatives;
    if (choice) {
        const nurex_choice_plan *plan = &tree->choices[choice];
        return fixed->choice == choice
            && plan->group.words_only && plan->literal_type == EXACT
            && fixed->chars == tree->width.min && tree->width.min == tree->width.max;
    }
    for (U32 i = 2; i < tree->count; i++) {
        const nurex_node *node = tree->nodes[i];
        if (node->repeat_min != node->repeat_max)
            return FALSE;
        if (i == 2 && node->kind == NU_ANCHOR && node->op == SBOL
            && (tree->search.anchors & PREGf_ANCH_SBOL))
            continue;
        if (node->kind == NU_SEQUENCE
            || ((node->kind == NU_CHOICE || node->kind == NU_ATOMIC)
                && tree->nodes[i + 1]->after == node->after))
            continue;
        if (node->kind != NU_LITERAL || !IS_EXACT_OR_NF(node->op))
            return FALSE;
    }
    return tree->search.checks[0].chars == tree->width.min;
}

static void
S_nurex_plan_search(pTHX_ RExC_state_t *pRExC_state, const nurex_width_entry *widths)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_SEARCH;

    struct nurex_tree *tree = pRExC_state->nurex;
    const bool has_gpos = cBOOL(RExC_seen & REG_GPOS_SEEN);
    /* Node zero is a valid start class for a top-level trie. */
    tree->search.start_class = tree->count;
    tree->search.prefix_end = nurex_search_prefix(tree, widths,
                                         cBOOL(RExC_seen & REG_VERBARG_SEEN));
    if (!has_gpos && !tree->search.prefix_end)
        return;

    nurex_position *positions;
    Newxz(positions, tree->count, nurex_position);
    SAVEFREEPV(positions);
    nurex_positions(tree, widths, positions);
    if (has_gpos)
        nurex_plan_gpos(tree, positions);
    /* An initial \G needs no backup from pos(), even when it occurs
     * in only one arm. Leave earlier starts to the executor. */
    if (!has_gpos || (!(tree->search.anchors & PREGf_GPOS_FLOAT)
                      && !tree->search.gofs && tree->search.prefix_end))
    {
        const bool full = tree->search.prefix_end == tree->count;
        if (full)
            nurex_mark_tails(tree, positions);
        nurex_choose_literals(tree, positions, widths, tree->search.checks);
        if (tree->features.folds)
            nurex_fold_checks(tree, positions);
        if (full) {
            tree->search.anchors |= nurex_start_anchors(tree, positions);
            nurex_plan_end(tree, positions, tree->search.checks);
            tree->search.check_all = nurex_literal_only(tree);
        }
        else {
            /* The floating search can back up past a SKIP restart.
             * On "aaabc", .?a(*SKIP)b must retry at 2, never at 1. */
            Zero(&tree->search.checks[1], 1, nurex_literal_check);
        }
    }
}
