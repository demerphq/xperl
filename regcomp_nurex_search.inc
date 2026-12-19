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

static void
S_nurex_plan_search(pTHX_ RExC_state_t *pRExC_state, const nurex_width_entry *widths)
{
    PERL_ARGS_ASSERT_NUREX_PLAN_SEARCH;

    struct nurex_tree *tree = pRExC_state->nurex;
    const bool has_gpos = cBOOL(RExC_seen & REG_GPOS_SEEN);
    /* Node zero is a valid start class for a top-level trie. */
    tree->search.start_class = tree->count;
    if (!has_gpos)
        return;

    nurex_position *positions;
    Newxz(positions, tree->count, nurex_position);
    SAVEFREEPV(positions);
    nurex_positions(tree, widths, positions);
    if (has_gpos)
        nurex_plan_gpos(tree, positions);
}
