/* Character class representation shared by the regex compilers.
 * The parser resolves the set and its runtime dependencies. The emitter
 * can then choose a compact test or populate an ANYOF node. */

/* A compact character class takes at most one argument. END means
 * the caller still needs to consider other representations. */
struct regclass_plan {
    U32 arg;
    U8 flags;
    U8 op;
};

/* Dependencies of a class that are resolved at match time. */
enum {
    HAS_USER_DEFINED_PROPERTY = 0x01,
    HAS_D_RUNTIME_DEPENDENCY  = 0x02,
    HAS_L_RUNTIME_DEPENDENCY  = 0x04
};

static void
S_add_class_choice(pTHX_ resolved_regclass *resolved, SV *entry, STRLEN count)
{
    PERL_ARGS_ASSERT_ADD_CLASS_CHOICE;

    if (!resolved->multi_matches) {
        resolved->multi_matches = newAV();
        SAVEFREESV(MUTABLE_SV(resolved->multi_matches));
    }
    /* The list takes a reference of its own, so give up the caller's. */
    if (entry) {
        add_multi_match(resolved->multi_matches, entry, count);
        SvREFCNT_dec_NN(entry);
    }
}

/* Under use bytes a wide escape denotes one atom. If a sequence
 * contains a wide character, encode the whole sequence, including
 * any Latin-1 characters, before applying folds to individual octets. */
static void
S_add_octet_choice(pTHX_ resolved_regclass *resolved, UV value, AV *sequence)
{
    PERL_ARGS_ASSERT_ADD_OCTET_CHOICE;

    AV *bytes = newAV_mortal();
    const SSize_t last = sequence ? AvFILLp(sequence) : 0;
    for (SSize_t i = 0; i <= last; i++) {
        const UV cp = sequence ? SvUV(AvARRAY(sequence)[i]) : value;
        U8 buf[UTF8_MAXBYTES + 1];
        const U8 *end = uv_to_utf8(buf, cp);
        for (const U8 *p = buf; p < end; p++)
            av_push_simple(bytes, newSVuv(*p));
    }
    add_class_choice(resolved, SvREFCNT_inc_NN(MUTABLE_SV(bytes)), av_count(bytes));
}

/* Under /ii the members of a class that is not negated are alternatives. One
 * written as a single character comes after the properties, so if one of those
 * is not defined yet, the match has to look it up first. Return the characters
 * in 'written' that this is true for, as a mortal. The others are also in a
 * property or a named class that is known, which are tried before that. */
static SV *
S_class_waiting_members(pTHX_ SV *written, SV * const *others, Size_t count)
{
    PERL_ARGS_ASSERT_CLASS_WAITING_MEMBERS;

    SV *waiting = sv_2mortal(invlist_clone(written, NULL));
    for (Size_t i = 0; i < count; i++)
        if (others[i])
            invlist_subtract_(waiting, others[i], &waiting);
    return waiting;
}

/* Take the members that wait for an undefined name out of 'members', and put
 * them behind the names. They become part of the class when all names have
 * been looked up. Return the new list of names, as a mortal. */
static SV *
S_defer_waiting_members(pTHX_ SV *names, SV *waiting, SV **members)
{
    PERL_ARGS_ASSERT_DEFER_WAITING_MEMBERS;

    /* A rewrite may have taken some of them out of the class. */
    SV *deferred = NULL;
    invlist_intersection_(waiting, *members, &deferred);
    SAVEFREESV(deferred);
    invlist_subtract_(*members, deferred, members);

    SV * const list = sv_mortalcopy(names);
    UV start, end;
    invlist_iterinit(deferred);
    while (invlist_iternext(deferred, &start, &end)) {
        /* An open range ends above what can be written in such a list. */
        end = MIN(end, MAX_LEGAL_CP);
        sv_catpvf(list, "%" UVXf "\t%" UVXf "\n", start, end);
    }
    return list;
}

/* The rewrite made some letters of a class an arm of their own. If a known set
 * has such a letter too, put it back in the list of the known members, so that
 * the match does not need an undefined name to decide on it. The matcher finds
 * it there and in the list of taken letters, and leaves it to the arm. */
static void
S_keep_taken_letters(pTHX_ RExC_state_t *pRExC_state, const regnode *node,
                     const resolved_regclass *set)
{
    PERL_ARGS_ASSERT_KEEP_TAKEN_LETTERS;

    /* The letters of a class under /l stay in it. */
    assert(!set->locale_properties);

    AV * const parts = AV_FROM_REF(MUTABLE_SV(
                            RExC_rxi->data->data[ANYOF_AUX_DATA_SLOT(node)]));
    av_store(parts, TAKEN_LETTERS_INDEX, invlist_clone(set->taken, NULL));

    SV *known = NULL;
    invlist_subtract_(set->taken, set->waiting, &known);
    invlist_union_(AvARRAY(parts)[INVLIST_INDEX], known,
                   &AvARRAY(parts)[INVLIST_INDEX]);
    SvREFCNT_dec_NN(known);
}

static void
S_populate_regclass(pTHX_ RExC_state_t *pRExC_state, regnode *node,
                     SV *cp_list, SV *utf8_only, SV *runtime_defns,
                     SV *locale_only, U32 posixl, bool invert, AV *locale_properties)
{
    PERL_ARGS_ASSERT_POPULATE_REGCLASS;

    populate_anyof_bitmap_from_invlist(node, &cp_list);
    if (posixl)
        ANYOF_POSIXL_SET_TO_BITMAP(node, posixl);
    if (invert)
        ANYOF_FLAGS(node) |= ANYOF_INVERT;

    /* Only unconditional members belong in the bitmap. */
    if (utf8_only) {
        if (cp_list) {
            invlist_union_(cp_list, utf8_only, &cp_list);
            SvREFCNT_dec_NN(utf8_only);
        }
        else {
            cp_list = utf8_only;
        }
        ANYOF_FLAGS(node) |= ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
    }
    set_ANYOF_arg(pRExC_state, node, cp_list, runtime_defns, locale_only,
                  locale_properties);
    SvREFCNT_dec(cp_list);
    SvREFCNT_dec(locale_only);
}

/* Handle sets whose result is a built-in whole-character test. */
static U8
S_select_basic_regclass(pTHX_ SV *cp_list, SV *only_utf8_locale_list,
                        U32 has_runtime_dependency, U32 posixl, bool invert,
                        struct regclass_plan *plan)
{
    PERL_ARGS_ASSERT_SELECT_BASIC_REGCLASS;

    const UV len = cp_list ? invlist_len_(cp_list) : 0;
    const UV *bounds = len ? invlist_array(cp_list) : NULL;
    if (len == 1 && bounds[0] == 0)
        return invert ? OPFAIL : SANY;

    if (posixl) {
        /* Any named class plus its own complement covers the whole locale. */
        for (int namedclass = 0; namedclass < ANYOF_POSIXL_MAX; namedclass += 2) {
            if (POSIXL_TEST(posixl, namedclass) && POSIXL_TEST(posixl, namedclass + 1))
                return invert ? OPFAIL : SANY;
        }

        /* The bitmap supplies the locale-dependent bytes. The rest of the
         * set must agree with the corresponding Unicode class. That can't be
         * checked if a user-defined property is not known yet, nor if some
         * characters match only in a UTF-8 locale. */
        if (isPOWER_OF_2(posixl) && (!len || bounds[0] > U8_MAX)
            && !only_utf8_locale_list
            && !(has_runtime_dependency & HAS_USER_DEFINED_PROPERTY))
        {
            const int namedclass = single_1bit_pos32(posixl);
            const U8 classnum = namedclass_to_classnum(namedclass);
            const bool negative = namedclass != classnum_to_namedclass(classnum);
            SV *above_latin1 = NULL;
            invlist_intersection_maybe_complement_2nd_(
                PL_AboveLatin1, PL_XPosix_ptrs[classnum], negative, &above_latin1);
            const bool equivalent = invlistEQ_(above_latin1, cp_list, false);
            SvREFCNT_dec_NN(above_latin1);
            if (equivalent) {
                plan->flags = classnum;
                return invert ^ negative ? NPOSIXL : POSIXL;
            }
        }
    }

    if (!has_runtime_dependency) {
        if (!len)
            return invert ? SANY : OPFAIL;
        if (!invert && len == 3 && bounds[0] == 0
            && bounds[1] == '\n' && bounds[2] == '\n' + 1)
            return REG_ANY;
    }
    return END;
}

static U8
S_select_regclass(pTHX_ SV *cp_list, SV *upper_latin1_only_utf8_matches,
                  U32 has_runtime_dependency, U8 anyof_flags, bool invert,
                  bool single_range, UV low, UV high, struct regclass_plan *plan)
{
    PERL_ARGS_ASSERT_SELECT_REGCLASS;

    U8 op;

    if (! has_runtime_dependency) {
        /* See if this can be turned into an ANYOFM node. */
        struct regnode_1 node;
        op = optimize_invariant_class(cp_list, (regnode *) &node);

        if (op != END) {
            plan->arg = ARG1u(&node);
            plan->flags = FLAGS(&node);
            return op;
        }

        /* XXX We could create an ANYOFR_LOW node here if we saved above if
         * all were invariants, it wasn't inverted, and there is a single
         * range.  This would be faster than some of the posix nodes we create
         * below like /\d/a, but would be twice the size.  Without having
         * actually measured the gain, khw doesn't think the tradeoff is
         * really worth it */
    }

    if (! (anyof_flags & ANYOF_LOCALE_FLAGS)) {
        PERL_UINT_FAST8_T type;
        SV * intersection = NULL;
        SV* d_invlist = NULL;

        /* See if this matches any of the POSIX classes.  The POSIXA and
         * POSIXD ones are about the same speed as ANYOF ops, but take less
         * room; the ones that have above-Latin1 code point matches are
         * somewhat faster than ANYOF. */

        for (type = POSIXA; type >= POSIXD; type--) {
            int posix_class;

            if (type == POSIXL) {   /* But not /l posix classes */
                continue;
            }

            for (posix_class = 0;
                 posix_class <= HIGHEST_REGCOMP_DOT_H_SYNC_;
                 posix_class++)
            {
                SV** our_code_points = &cp_list;
                SV** official_code_points;
                int try_inverted;

                if (type == POSIXA) {
                    official_code_points = &PL_Posix_ptrs[posix_class];
                }
                else {
                    official_code_points = &PL_XPosix_ptrs[posix_class];
                }

                /* Skip non-existent classes of this type.  e.g. \v only has
                 * an entry in PL_XPosix_ptrs */
                if (! *official_code_points) {
                    continue;
                }

                /* Try both the regular class, and its inversion */
                for (try_inverted = 0; try_inverted < 2; try_inverted++) {
                    bool this_inverted = invert ^ try_inverted;

                    if (type != POSIXD) {

                        /* This class that isn't /d can't match if we have /d
                         * dependencies */
                        if (has_runtime_dependency
                                                & HAS_D_RUNTIME_DEPENDENCY)
                        {
                            continue;
                        }
                    }
                    else /* is /d */ if (! this_inverted) {

                        /* All positive /d candidates use the same two
                         * sets. No upper Latin1 character can match
                         * unconditionally. For a UTF-8 target add the
                         * characters that match only under /u rules. */
                        if (!intersection)
                            invlist_intersection_(cp_list, PL_UpperLatin1,
                                                   &intersection);
                        if (invlist_len_(intersection) != 0)
                            continue;

                        if (upper_latin1_only_utf8_matches) {
                            if (!d_invlist)
                                invlist_union_(cp_list,
                                               upper_latin1_only_utf8_matches,
                                               &d_invlist);
                            our_code_points = &d_invlist;
                        }
                    }
                    else {  /* POSIXD, inverted.  If this doesn't have this
                               flag set, it isn't /d. */
                        if (! (anyof_flags
                               & ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared))
                        {
                            continue;
                        }

                        our_code_points = &cp_list;
                    }

                    /* Here, have weeded out some things.  We want to see if
                     * the list of characters this node contains
                     * ('*our_code_points') precisely matches those of the
                     * class we are currently checking against
                     * ('*official_code_points'). */
                    if (invlistEQ_(*our_code_points,
                                   *official_code_points,
                                   try_inverted))
                    {
                        /* Here, they precisely match.  Optimize this ANYOF
                         * node into its equivalent POSIX one of the correct
                         * type, possibly inverted.
                         *
                         * Some of these nodes match a single range of
                         * characters (or [:alpha:] matches two parallel
                         * ranges on ASCII platforms).  The array lookup at
                         * execution time could be replaced by a range check
                         * for such nodes.  But regnodes are a finite
                         * resource, and the possible performance boost isn't
                         * large, so this hasn't been done.  An attempt to use
                         * just one node (and its inverse) to encompass all
                         * such cases was made in
                         * d62feba66bf43f35d092bb026694f927e9f94d38.  But the
                         * shifting/masking it used ended up being slower than
                         * the array look up, so it was reverted */
                        op = (try_inverted)
                            ? type + NPOSIXA - POSIXA
                            : type;
                        plan->flags = (U8) posix_class;
                        SvREFCNT_dec(d_invlist);
                        SvREFCNT_dec(intersection);
                        return op;
                    }
                }
            }
        }
        SvREFCNT_dec(d_invlist);
        SvREFCNT_dec(intersection);
    }

    /* If it is a single contiguous range, ANYOFR is an efficient regnode,
     * both in size and speed.  Currently, a 20 bit range base (smallest code
     * point in the range), and a 12 bit maximum delta are packed into a 32
     * bit word.  This allows for using it on all of the Unicode code points
     * except for the highest plane, which is only for private use code
     * points.  khw doubts that a bigger delta is likely in real world
     * applications */
    if (     single_range
        && ! has_runtime_dependency
        &&   anyof_flags == 0
        &&   low < (1 << ANYOFR_BASE_BITS)
        &&   high - low
                < ((1U << (sizeof(ARG1u_LOC(NULL))
                               * CHARBITS - ANYOFR_BASE_BITS))))

    {
        U8 low_utf8[UTF8_MAXBYTES+1];
        U8 high_utf8[UTF8_MAXBYTES+1];

        op = ANYOFR;
        plan->arg = (U32)(low | (high - low) << ANYOFR_BASE_BITS);

        /* Place the lowest UTF-8 start byte in the flags field, so as to
         * allow efficient ruling out at run time of many possible inputs.  */
        (void) uv_to_utf8(low_utf8, low);
        (void) uv_to_utf8(high_utf8, high);

        /* If all code points share the same first byte, this can be an
         * ANYOFRb.  Otherwise store the lowest UTF-8 start byte which can
         * quickly rule out many inputs at run-time without having to compute
         * the code point from UTF-8.  For EBCDIC, we use I8, as not doing
         * that transformation would not rule out nearly so many things */
        if (low_utf8[0] == high_utf8[0]) {
            op = ANYOFRb;
            plan->flags = low_utf8[0];
        }
        else {
            plan->flags = NATIVE_UTF8_TO_I8(low_utf8[0]);
        }

        return op;
    }

    return END;
}

/* Specialize an above-bitmap set by the leading bytes of its UTF-8 members. */
static U8
S_select_high_regclass(pTHX_ RExC_state_t *pRExC_state, SV *cp_list,
                       SV *only_utf8_locale_list, UV lowest_cp,
                       U8 *anyof_flags, regnode_offset *ret)
{
    PERL_ARGS_ASSERT_SELECT_HIGH_REGCLASS;

    U8 low_utf8[UTF8_MAXBYTES+1];
    UV highest_cp = invlist_highest(cp_list);

    /* Currently the maximum allowed code point by the system is IV_MAX.
     * Higher ones are reserved for future internal use.  This particular
     * regnode can be used for higher ones, but we can't calculate the
     * code point of those.  IV_MAX suffices though, as it will be a large
     * first byte */
    Size_t low_len = uv_to_utf8(low_utf8, MIN(lowest_cp, IV_MAX))
                   - low_utf8;

    /* We store the lowest possible first byte of the UTF-8
     * representation, using the flags field.  This allows for quick
     * ruling out of some inputs without having to convert from UTF-8 to
     * code point.  For EBCDIC, we use I8, as not doing that
     * transformation would not rule out nearly so many things */
    *anyof_flags = NATIVE_UTF8_TO_I8(low_utf8[0]);

    U8 op = ANYOFH;

    /* If the first UTF-8 start byte for the highest code point in the
     * range is suitably small, we may be able to get an upper bound as
     * well */
    if (highest_cp <= IV_MAX) {
        U8 high_utf8[UTF8_MAXBYTES+1];
        Size_t high_len = uv_to_utf8(high_utf8, highest_cp) - high_utf8;

        /* If the lowest and highest are the same, we can get an exact
         * first byte instead of just a minimum or even a sequence of
         * exact leading bytes.  We signal these with different regnodes
         * */
        if (low_utf8[0] == high_utf8[0]) {
            Size_t len = find_first_differing_byte_pos(low_utf8,
                                                       high_utf8,
                                               MIN(low_len, high_len));
            if (len == 1) {

                /* No need to convert to I8 for EBCDIC as this is an exact
                 * match */
                *anyof_flags = low_utf8[0];

                if (high_len == 2) {
                    /* If the elements matched all have a 2-byte UTF-8
                     * representation, with the first byte being the same,
                     * we can use a compact, fast regnode. capable of
                     * matching any combination of continuation byte
                     * patterns.
                     *
                     * (A similar regnode could be created for the Latin1
                     * range; the complication being that it could match
                     * non-UTF8 targets.  The internal bitmap would serve
                     * both cases; with some extra code in regexec.c) */
                    op = ANYOFHbbm;
                    *ret = REGNODE_GUTS(pRExC_state, op,
                                        REGNODE_ARG_LEN(op));
                    FILL_NODE(*ret, op);
                    FIRST_BYTE((struct regnode_bbm *) REGNODE_p(*ret)) =
                                                            low_utf8[0];

                    /* The 64 bit (or 32 on EBCCDIC) map can be looked up
                     * directly based on the continuation byte, without
                     * needing to convert to code point */
                    populate_bitmap_from_invlist(
                        cp_list,

                        /* The base code point is from the start byte */
                        TWO_BYTE_UTF8_TO_NATIVE(low_utf8[0],
                                              UTF8_MIN_CONTINUATION_BYTE),

                        ((struct regnode_bbm *) REGNODE_p(*ret))->bitmap,
                        REGNODE_BBM_BITMAP_LEN);
                    RExC_emit += NODE_STEP_REGNODE + REGNODE_ARG_LEN(op);
                    return op;
                }
                else {
                    op = ANYOFHb;
                }
            }
            else {
                op = ANYOFHs;
                *ret = REGNODE_GUTS(pRExC_state, op,
                                   REGNODE_ARG_LEN(op) + STR_SZ(len));
                FILL_NODE(*ret, op);
                STR_LEN_U8((struct regnode_anyofhs *) REGNODE_p(*ret))
                                                                = len;
                Copy(low_utf8,  /* Add the common bytes */
                ((struct regnode_anyofhs *) REGNODE_p(*ret))->string,
                   len, U8);
                RExC_emit = REGNODE_OFFSET(REGNODE_AFTER_varies(REGNODE_p(*ret)));
                set_ANYOF_arg(pRExC_state, REGNODE_p(*ret), cp_list,
                                          NULL, only_utf8_locale_list, NULL);
                return op;
            }
        }
        else if (NATIVE_UTF8_TO_I8(high_utf8[0]) <= MAX_ANYOF_HRx_BYTE) {

            /* Here, the high byte is not the same as the low, but is
             * small enough that its reasonable to have a loose upper
             * bound, which is packed in with the strict lower bound.  See
             * comments at the definition of MAX_ANYOF_HRx_BYTE.  On
             * EBCDIC platforms, I8 is used.  On ASCII platforms I8 is the
             * same thing as UTF-8 */

            U8 bits = 0;
            U8 max_range_diff = MAX_ANYOF_HRx_BYTE - *anyof_flags;
            U8 range_diff = NATIVE_UTF8_TO_I8(high_utf8[0])
                        - *anyof_flags;

            if (range_diff <= max_range_diff / 8) {
                bits = 3;
            }
            else if (range_diff <= max_range_diff / 4) {
                bits = 2;
            }
            else if (range_diff <= max_range_diff / 2) {
                bits = 1;
            }
            *anyof_flags = (*anyof_flags - 0xC0) << 2 | bits;
            op = ANYOFHr;
        }
    }
    return op;
}

static U8
S_select_exact_regclass(pTHX_ RExC_state_t *pRExC_state, SV *cp_list,
                        SV *upper_latin1_only_utf8_matches,
                        U32 has_runtime_dependency, bool computed, UV *result)
{
    PERL_ARGS_ASSERT_SELECT_EXACT_REGCLASS;

    U8 op = END;    /* The returned node-type, initialized to an impossible
                      one. */
    UV value = 0;
    PERL_UINT_FAST8_T i;
    UV partial_cp_count = 0;
    UV start[MAX_FOLD_FROMS+1] = { 0 }; /* +1 for the folded-to char */
    UV   end[MAX_FOLD_FROMS+1] = { 0 };
    UV lowest_cp = 0;

    /* A 'computed' class has all that it matches in its list already.  The
     * node chosen for it can't add folds, even under /i. */
    const bool folds = FOLD && ! computed;

    if (cp_list) { /* Count the code points in enough ranges that we would see
                      all the ones possible in any fold in this version of
                      Unicode */

        invlist_iterinit(cp_list);
        for (i = 0; i <= MAX_FOLD_FROMS; i++) {
            if (! invlist_iternext(cp_list, &start[i], &end[i])) {
                break;
            }
            partial_cp_count += end[i] - start[i] + 1;
        }

        invlist_iterfinish(cp_list);

        lowest_cp = start[0];
    }

    /* Next see if can optimize classes that contain just a few code points
     * into an EXACTish node.  The reason to do this is to let the optimizer
     * join this node with adjacent EXACTish ones, and ANYOF nodes require
     * runtime conversion to code point from UTF-8, which we'd like to avoid.
     *
     * An EXACTFish node can be generated even if not under /i, and vice
     * versa.  But care must be taken.  An EXACTFish node has to be such that
     * it only matches precisely the code points in the class, but we want to
     * generate the least restrictive one that does that, to increase the odds
     * of being able to join with an adjacent node.  For example, if the class
     * contains [kK], we have to make it an EXACTFAA node to prevent the
     * KELVIN SIGN from matching.  Whether we are under /i or not is
     * irrelevant in this case.  Less obvious is the pattern qr/[\x{02BC}]n/i.
     * U+02BC is MODIFIER LETTER APOSTROPHE. That is supposed to match the
     * single character U+0149 LATIN SMALL LETTER N PRECEDED BY APOSTROPHE.
     * And so even though there is no simple fold that includes \X{02BC},
     * there is a multi-char fold that does, and so the node generated for it
     * must be an EXACTFish one.  On the other hand qr/:/i should generate an
     * EXACT_NF node since the colon participates in no fold whatsoever, and
     * marking it EXACT_NF tells the optimizer the target string cannot match
     * unless it has a colon in it. */
    if (inRANGE(partial_cp_count, 1, MAX_FOLD_FROMS + 1))
    {
        /* We can always make a single code point class into an EXACTish node.
         * */
        if (partial_cp_count == 1 && ! upper_latin1_only_utf8_matches) {
            if (LOC) {

                /* Here is /l:  Use EXACTL, except if there is a fold not
                 * known until runtime so shows as only a single code point
                 * here.  For code points above 255, we know which can cause
                 * problems by having a potential fold to the Latin1 range. */
                if (  ! FOLD
                    || (     lowest_cp > 255
                        && ! is_PROBLEMATIC_LOCALE_FOLD_cp(lowest_cp)))
                {
                    op = EXACTL;
                }
                else if (folds) {
                    op = EXACTFL;
                }
            }
            else if (! FOLD) { /* Not /l and not /i */
                op = (lowest_cp < 256) ? EXACT : EXACT_REQ8;
            }
            else if (lowest_cp < 256) { /* /i, not /l, and the code point is
                                          small */

                /* Under /i, it gets a little tricky.  A code point that
                 * doesn't participate in a fold should be an EXACT_NF node.
                 * We know this one isn't the result of a simple fold, or
                 * there'd be more than one code point in the list, but it
                 * could be part of a multi-character fold.  In that case we
                 * better not create an EXACT_NF node, as we would wrongly be
                 * telling the optimizer that this code point must be in the
                 * target string, and that is wrong.  This is because if the
                 * sequence around this code point forms a multi-char fold,
                 * what needs to be in the string could be the code point that
                 * folds to the sequence.
                 *
                 * This handles the case of below-255 code points, as we have
                 * an easy look up for those.  The next clause handles the
                 * above-256 one */
                op = ! IS_IN_SOME_FOLD_L1(lowest_cp)
                     ? EXACT_NF
                     : folds ? EXACTFU : EXACT;
            }
            else {  /* /i, larger code point.  Since we are under /i, and have
                       just this code point, either it can't fold to something
                       else, so PL_InMultiCharFold applies to it, or it was
                       computed and must not fold */
                op = (folds && invlist_contains_cp_(PL_InMultiCharFold,
                                                    lowest_cp))
                         ? EXACTFU_REQ8
                         : invlist_contains_cp_(PL_in_some_fold, lowest_cp)
                           ? EXACT_REQ8
                           : EXACT_NF_REQ8;
                /* A fold excluded by /aa does not make the character
                 * globally non-folding.  Keep EXACT_REQ8 so a join with a
                 * neighboring /u node cannot change its matching rules. */
                }

                value = lowest_cp;
        }
        else if (  ! (has_runtime_dependency & ~HAS_D_RUNTIME_DEPENDENCY)
                 && invlist_contains_cp_(PL_in_some_fold, lowest_cp))
        {
            /* Here, the only runtime dependency, if any, is from /d, and the
             * class matches more than one code point, and the lowest code
             * point participates in some fold.  It might be that the other
             * code points are /i equivalent to this one, and hence they would
             * be representable by an EXACTFish node.  Above, we eliminated
             * classes that contain too many code points to be EXACTFish, with
             * the test for MAX_FOLD_FROMS
             *
             * First, special case the ASCII fold pairs, like 'B' and 'b'.  We
             * do this because we have EXACTFAA at our disposal for the ASCII
             * range */
            if (partial_cp_count == 2 && isASCII(lowest_cp)) {

                /* The only ASCII characters that participate in folds are
                 * alphabetics */
                assert(isALPHA(lowest_cp));
                if (   end[0] == start[0]   /* First range is a single
                                               character, so 2nd exists */
                    && isALPHA_FOLD_EQ(start[0], start[1]))
                {
                    /* Here, is part of an ASCII fold pair */

                    if (   ASCII_FOLD_RESTRICTED
                        || HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(lowest_cp))
                    {
                        /* If the second clause just above was true, it means
                         * we can't be under /i, or else the list would have
                         * included more than this fold pair.  Therefore we
                         * have to exclude the possibility of whatever else it
                         * is that folds to these, by using EXACTFAA */
                        op = EXACTFAA;
                    }
                    else if (HAS_NONLATIN1_FOLD_CLOSURE(lowest_cp)) {

                        /* Here, there's no simple fold that lowest_cp is part
                         * of, but there is a multi-character one.  If we are
                         * not under /i, we want to exclude that possibility;
                         * if under /i, we want to include it */
                        op = folds ? EXACTFU : EXACTFAA;
                    }
                    else {

                        /* Here, the only possible fold lowest_cp participates
                         * in is with start[1].  /i or not isn't relevant */
                        op = EXACTFU;
                    }

                    value = toFOLD(lowest_cp);
                }
            }
            else if (  ! upper_latin1_only_utf8_matches
                     || (   invlist_len_(upper_latin1_only_utf8_matches) == 2
                         && PL_fold_latin1[
                           invlist_highest(upper_latin1_only_utf8_matches)]
                         == lowest_cp))
            {
                /* Here, the smallest character is non-ascii or there are more
                 * than 2 code points matched by this node.  Also, we either
                 * don't have /d UTF-8 dependent matches, or if we do, they
                 * look like they could be a single character that is the fold
                 * of the lowest one is in the always-match list.  This test
                 * quickly excludes most of the false positives when there are
                 * /d UTF-8 depdendent matches.  These are like LATIN CAPITAL
                 * LETTER A WITH GRAVE matching LATIN SMALL LETTER A WITH
                 * GRAVE iff the target string is UTF-8.  (We don't have to
                 * worry above about exceeding the array bounds of
                 * PL_fold_latin1[] because any code point in
                 * 'upper_latin1_only_utf8_matches' is below 256.)
                 *
                 * EXACTFAA would apply only to pairs (hence exactly 2 code
                 * points) in the ASCII range, so we can't use it here to
                 * artificially restrict the fold domain, so we check if the
                 * class does or does not match some EXACTFish node.  Further,
                 * if we aren't under /i, both:
                 *  1) the folds of all characters in the class must be
                 *     included in the class.  Since the class consists of
                 *     single characters, that means the folds must all be
                 *     single characters.  If A folds to B which folds to C,
                 *     the Unicode database skips the intermediate B, and says
                 *     that A folds to C.  That means the folds of all
                 *     characters in the class must be the same.
                 *  2) the fold-to character can't be part of a
                 *     multi-character fold.  That is if A folds to Z, we
                 *     can't have anywhere in Unicode another character B,
                 *     such that B folds to any of
                 *          C Z
                 *          Z D
                 *          C Z D
                 *     The reason for this as the sequence around Z could be
                 *     that multi-character fold, and we don't here know the
                 *     context, so we'd have to assume it is that multi-char
                 *     fold, to prevent potential bugs.
                 *
                 * To do the general case, we first find the fold of the
                 * lowest code point (which may be higher than that lowest
                 * unfolded one), then find everything that folds to it.  (The
                 * data structure we have only maps from the folded code
                 * points, so we have to do the earlier step.) */

                Size_t foldlen;
                U8 foldbuf[UTF8_MAXBYTES_CASE];
                UV folded = to_uni_fold_flags_(lowest_cp, foldbuf, &foldlen,
                                               FOLD_FLAGS_FULL);
                /* Fold can't be multi-char */
                if (foldlen == UNISKIP(folded)) {
                    U32 first_fold;
                    const U32 * remaining_folds;
                    Size_t folds_to_this_cp_count = inverse_folds_(
                                                            folded,
                                                            &first_fold,
                                                            &remaining_folds);
                    Size_t folds_count = folds_to_this_cp_count + 1;
                    SV * fold_list = new_invlist_(folds_count);
                    unsigned int i;

                    /* If there are UTF-8 dependent matches, create a
                     * temporary list of what this node matches, including
                     * them. */
                    SV * all_cp_list = NULL;
                    SV ** use_this_list = &cp_list;

                    if (upper_latin1_only_utf8_matches) {
                        all_cp_list = new_invlist_(0);
                        use_this_list = &all_cp_list;
                        invlist_union_(cp_list,
                                       upper_latin1_only_utf8_matches,
                                       use_this_list);
                    }

                    /* Having gotten everything that participates in the fold
                     * containing the lowest code point, we turn that into an
                     * inversion list, making sure everything is included. */
                    fold_list = add_cp_to_invlist(fold_list, lowest_cp);
                    fold_list = add_cp_to_invlist(fold_list, folded);
                    if (folds_to_this_cp_count > 0) {
                        fold_list = add_cp_to_invlist(fold_list, first_fold);
                        for (i = 0; i + 1 < folds_to_this_cp_count; i++) {
                            fold_list = add_cp_to_invlist(fold_list,
                                                          remaining_folds[i]);
                        }
                    }

                    /* If the fold list is identical to what's in this ANYOF
                     * node, the node can be represented by an EXACTFish one
                     * instead */
                    if (invlistEQ_(*use_this_list, fold_list,
                                   0 /* Don't complement */ )
                    ) {

                        /* But, we have to be careful, as mentioned above.
                         * Just the right sequence of characters could match
                         * this if it is part of a multi-character fold.  That
                         * IS what we want if we are under /i.  But it ISN'T
                         * what we want if not under /i, as it could match
                         * when it shouldn't.  So, when we aren't under /i and
                         * this character participates in a multi-char fold,
                         * we don't optimize into an EXACTFish node.  So, for
                         * each case below we have to check if we are folding,
                         * and if not, if it is not part of a multi-char fold.
                         * */
                        if (lowest_cp > 255) {    /* Highish code point */
                            if (folds || ! invlist_contains_cp_(
                                                           PL_InMultiCharFold,
                                                           folded))
                            {
                                op = (LOC)
                                     ? EXACTFLU8
                                     : (ASCII_FOLD_RESTRICTED)
                                       ? EXACTFAA
                                       : EXACTFU_REQ8;
                                value = folded;
                            }
                        }   /* Below, the lowest code point < 256 */
                        else if (    folds
                                 &&  folded == 's'
                                 &&  DEPENDS_SEMANTICS)
                        {   /* An EXACTF node containing a single character
                               's', can be an EXACTFU if it doesn't get joined
                               with an adjacent 's'.  If it does, the result
                               differs between /d and /u. */
                            op = EXACTFU_S_EDGE;
                            RExC_seen_d_op = true;
                            value = folded;
                        }
                        else if (     folds
                                 || ! HAS_NONLATIN1_FOLD_CLOSURE(lowest_cp))
                        {
                            if (upper_latin1_only_utf8_matches) {
                                op = EXACTF;

                                /* We can't use the fold, as that only matches
                                 * under UTF-8 */
                                value = lowest_cp;
                            }
                            else if (     UNLIKELY(lowest_cp == MICRO_SIGN)
                                     && ! UTF)
                            {   /* EXACTFUP is a special node for this
                                   character */
                                op = (ASCII_FOLD_RESTRICTED)
                                     ? EXACTFAA
                                     : EXACTFUP;
                                value = MICRO_SIGN;
                            }
                            else if (     ASCII_FOLD_RESTRICTED
                                     && ! isASCII(lowest_cp))
                            {   /* For ASCII under /iaa, we can use EXACTFU
                                   below */
                                op = EXACTFAA;
                                value = folded;
                            }
                            else {
                                op = EXACTFU;
                                value = folded;
                            }
                        }
                    }

                    SvREFCNT_dec_NN(fold_list);
                    SvREFCNT_dec(all_cp_list);
                }
            }
        }
    }

    /* This is a kludge to the special casing issues with this
     * ligature under /aa.  FB05 should fold to FB06, but the call
     * above to to_uni_fold_flags_() didn't find this, as it
     * didn't use the /aa restriction in order to not miss other
     * folds that would be affected.  This is the only instance
     * likely to ever be a problem in all of Unicode.  So special
     * case it.  A node that doesn't fold matches just the value it has. */
    if (   op != END
        && isEXACTFish(op)
        && value == LATIN_SMALL_LIGATURE_LONG_S_T
        && ASCII_FOLD_RESTRICTED)
    {
        value = LATIN_SMALL_LIGATURE_ST;
    }
    *result = value;
    return op;
}

static U8
S_optimize_regclass(pTHX_
                    RExC_state_t *pRExC_state,
                    SV * cp_list,
                    SV* only_utf8_locale_list,
                    SV* upper_latin1_only_utf8_matches,
                    const U32 has_runtime_dependency,
                    const U32 posixl,
                    const bool computed,
                    U8  * anyof_flags,
                    bool * invert,
                    regnode_offset * ret,
                    I32 *flagp
                  )
{
    PERL_ARGS_ASSERT_OPTIMIZE_REGCLASS;

    /* This function exists just to make S_regclass() smaller.  It extracts
     * out the code that looks for potential optimizations away from a full
     * generic ANYOF node.  The parameter names are the same as the
     * corresponding variables in S_regclass.
     *
     * It returns the new op (the impossible END one if no optimization found)
     * and sets *ret to any created regnode.  If the new op is sufficiently
     * like plain ANYOF, it leaves *ret unchanged for allocation in
     * S_regclass.
     *
     * Certain of the parameters may be updated as a result of the changes
     * herein */

    U8 op;
    const bool single_range = cp_list && invlist_len_(cp_list) <= 2;
    const UV lowest_cp = cp_list && invlist_len_(cp_list)
                       ? invlist_lowest(cp_list) : 0;
    const UV high = single_range && invlist_len_(cp_list)
                  ? invlist_highest(cp_list) : 0;
    struct regclass_plan basic = { 0 };
    op = select_basic_regclass(cp_list, only_utf8_locale_list,
                               has_runtime_dependency, posixl, *invert, &basic);
    if (op != END) {
        if (op == OPFAIL) {
            *flagp &= ~(SIMPLE|HASWIDTH);
            *ret = reg1node(pRExC_state, op, 0);
            RExC_seen |= REG_OPFAIL_SEEN;
        }
        else {
            *ret = reg_node(pRExC_state, op);
            FLAGS(REGNODE_p(*ret)) = basic.flags;
            if (op == REG_ANY || op == SANY)
                MARK_NAUGHTY(1);
        }
        return op;
    }
    if (has_runtime_dependency & HAS_USER_DEFINED_PROPERTY)
        return END;

    if (!posixl && !*invert) {
        UV value;
        op = select_exact_regclass(pRExC_state, cp_list,
                                   upper_latin1_only_utf8_matches,
                                   has_runtime_dependency, computed, &value);

        /* A folding literal could take part in a fold to several characters,
         * alone or joined to its neighbours, which simple folding rules out.
         * As a class it already lists all that it matches. */
        if (op != END && FOLD_SIMPLE && isEXACTFish(op)) {
            op = END;
        }

        /* Under 'use bytes' the pattern is octets and must not become UTF-8,
         * so a class whose only match is above 0xFF, as a user-defined
         * property or a wildcard can give, stays a class.  Like any member
         * above 0xFF of a property there, it never matches. */
        if (op != END && value > 255 && UNLIKELY(IN_BYTES)) {
            assert(! UTF);
            op = END;
        }

        /* A computed set, including a property wildcard, may contain just
         * one wide character. Making a literal of it must not change /d
         * elsewhere in the pattern. Written characters already asked for
         * Unicode rules when the class was parsed. */
        if (op != END && value > 255 && !UTF && !RExC_uni_semantics) {
            op = END;
        }
        if (op != END) {
            U8 len;

            /* Here, we have calculated what EXACTish node to use.  Have to
             * convert to UTF-8 if not already there */
            if (value > 255 && !UTF) {
                SvREFCNT_dec(cp_list);
                REQUIRE_UTF8(flagp);
            }

            len = (UTF) ? UVCHR_SKIP(value) : 1;

            *ret = REGNODE_GUTS(pRExC_state, op, len);
            FILL_NODE(*ret, op);
            RExC_emit += NODE_STEP_REGNODE + STR_SZ(len);
            setSTR_LEN(REGNODE_p(*ret), len);
            if (len == 1) {
                *STRINGs(REGNODE_p(*ret)) = (U8) value;
            }
            else {
                uv_to_utf8((U8 *) STRINGs(REGNODE_p(*ret)), value);
            }

            return op;
        }
    }

    struct regclass_plan plan = { 0 };
    op = select_regclass(cp_list, upper_latin1_only_utf8_matches,
                         has_runtime_dependency, *anyof_flags, *invert,
                         single_range, lowest_cp, high, &plan);
    if (op != END) {
        *ret = REGNODE_ARG_LEN(op) ? reg1node(pRExC_state, op, plan.arg)
                                  : reg_node(pRExC_state, op);
        FLAGS(REGNODE_p(*ret)) = plan.flags;
        return op;
    }

    if (lowest_cp >= NUM_ANYOF_CODE_POINTS && !LOC
        && !upper_latin1_only_utf8_matches && !*anyof_flags)
        return select_high_regclass(pRExC_state, cp_list,
                                    only_utf8_locale_list, lowest_cp,
                                    anyof_flags, ret);
    return END;

}
