#ifndef PERL_REGCOMP_INTERNAL_H
#define PERL_REGCOMP_INTERNAL_H

#if defined(PERL_CORE) || defined(PERL_EXT_RE_BUILD)

#ifndef RE_OPTIMIZE_CURLYX_TO_CURLYM
#define RE_OPTIMIZE_CURLYX_TO_CURLYM 1
#endif
#ifndef RE_OPTIMIZE_CURLYX_TO_CURLYN
#define RE_OPTIMIZE_CURLYX_TO_CURLYN 1
#endif

#ifndef RE_OPTIMIZE_STCLASS_MATCH
#define RE_OPTIMIZE_STCLASS_MATCH 1
#endif

/* this is a chain of data about sub patterns we are processing that
   need to be handled separately/specially in study_chunk. Its so
   we can simulate recursion without losing state.  */
struct scan_frame;
struct study_call;
typedef struct scan_frame {
    regnode *last_regnode;      /* last node to process in this frame */
    regnode *next_regnode;      /* next node to process when last is reached */
    U32 prev_recursed_depth;
    I32 stopparen;              /* what stopparen do we use */
    bool in_gosub;              /* this or an outer frame is for GOSUB */
    bool gpos_grows;            /* calls to the group from within it take
                                   more text each time */
    I32 gosub_paren;            /* the group that a GOSUB entered, or -1 */
    U32 gpos_seen;              /* RExC_gpos_seen on entry */
    U32 gpos_recursed;          /* RExC_gpos_recursed at the last call to the
                                   group from within it */
    U32 gpos_recursed_before;   /* RExC_gpos_recursed on entry */
    SSize_t gpos_distance;      /* most a match can take before the entry */
    SSize_t stopmin;            /* stopmin on entry. A GOSUB frame has its
                                   own, and this is the caller's. */
    struct study_call *call;    /* where to keep what is found, or NULL */

    struct scan_frame *this_prev_frame; /* this previous frame */
    struct scan_frame *prev_frame;      /* previous frame */
    struct scan_frame *next_frame;      /* next frame */
} scan_frame;

/* What study_chunk() found when it followed a call to a group, kept so that
 * it need not go through the whole group for each call like it. The first
 * part is what the result depends on, besides the group itself. */
typedef struct study_call {
    U32 flags;                  /* the SCF_ flags in effect */
    I32 data_flags;             /* data->flags */
    U32 seen;                   /* RExC_seen */
    U32 changes;                /* RExC_study_changes */
    U32 class_changes;          /* RExC_study_class_changes, which matters if
                                   flags has SCF_DO_STCLASS */
    int is_inf;
    int chunk_is_inf;
    bool delta_is_inf;
    I32 is_par;
    bool lookbehind;            /* RExC_study_lookbehind */
    SSize_t last_close;         /* What data->last_closep and last_close_opp */
    regnode *last_close_op;     /* point to. These matter if uses_close. */
    regnode_ssc start_class;    /* set if flags has SCF_DO_STCLASS */
    regnode_ssc and_with;       /* set if flags has SCF_DO_STCLASS_OR */

    U32 closes;                 /* RExC_study_closes and */
    U32 close_uses;             /* RExC_study_close_uses before the call */

    bool valid;                 /* the rest is filled in */
    bool uses_close;
    bool sets_close;
    int new_is_inf;
    int new_chunk_is_inf;
    SSize_t min;                /* what the call adds to these three */
    SSize_t delta;
    I32 pars;
    I32 new_is_par;
    U32 new_flags;
    I32 new_data_flags;
    SSize_t new_last_close;
    regnode *new_last_close_op;
    regnode_ssc new_start_class;    /* set if flags has SCF_DO_STCLASS */
    regnode_ssc new_and_with;       /* set if new_flags has SCF_DO_STCLASS_OR */
} study_call;

/* Certain characters are output as a sequence with the first being a
 * backslash. */
#define isBACKSLASHED_PUNCT(c)  memCHRs("-[]\\^", c)


/* Character class resolution is shared by the two compilers. */
/* The RExC_seen flags for a backtracking verb and for a code block that
 * must run as written. With either, the result can depend on which
 * positions and paths the executor tries, so most search planning and
 * the rewrites that change those are skipped. Used by nurex only. */
enum { NU_SEEN_VERB_OR_CODE = REG_PESSIMIZE_SEEN | REG_VERBARG_SEEN };

/* The parts of a \P{} that has a sequence of characters in what it is the
 * complement of. */
enum class_complement {
    COMPLEMENT_SEQUENCES,   /* An array of arrays of code points */
    COMPLEMENT_CHARS,       /* The inversion list of the single characters in
                             * it, or undef if there are none */
    COMPLEMENT_SOURCE,      /* The text of the \P{} */
    COMPLEMENT_UTF8_LOCALE  /* The list for a UTF-8 locale.  This is only there
                             * in nurex, if the characters fold under /l.
                             * COMPLEMENT_CHARS then has no folds that depend on
                             * the locale */
};

/* A (?[ ]), or an operand of one, is an inversion list if it is a plain set of
 * characters.  Otherwise it is an array with these elements. */
enum regex_set_part {
    SET_CHARS,      /* The inversion list of the single characters that the set
                     * matches */
    SET_SEQUENCES,  /* An array of the sequences of characters in the set.
                     * Each is an array with an inversion list for every
                     * position, of the characters that can be there */
    SET_NEGATED,    /* True if this is the negation of the set with those
                     * sequences.  It then matches one character, in SET_CHARS,
                     * where none of the sequences does.
                     *
                     * In nurex this is about the longer members alone, and
                     * true if they are all but those in SET_SEQUENCES, as a
                     * '~' leaves them.  Such a set can be an operand, but it
                     * can't be matched */
    SET_SINGLES,    /* One of enum regex_set_singles */
    SET_TEXTS,      /* One of enum set_texts, for SET_SEQUENCES */
    SET_GUARDED     /* The single characters that the set matches only where
                     * some sequence does or doesn't match, as an array of
                     * arrays indexed by enum set_term.  No two of these can
                     * match at one position, nor can one of them and SET_CHARS.
                     * Only nurex has this element, and only for a set that
                     * has such characters */
};

/* Some single characters of a (?[ ]), and what has to be true for the set to
 * match one of them. */
enum set_term {
    TERM_CHARS,     /* The inversion list of the characters */
    TERM_TESTS      /* An array of arrays indexed by enum set_test.  All of
                     * them have to hold */
};

enum set_test {
    TEST_SEQUENCES, /* Those that are looked for at the position of the
                     * character, in the form that SET_SEQUENCES has */
    TEST_MATCHES,   /* Whether one of them has to match there, or none */
    TEST_ENDLESS,   /* True if it is about all texts of two or more characters
                     * but those sequences, as a '~' gives */
    TEST_STARTS     /* The inversion list of what they can start with */
};

/* The most terms that the single characters of a (?[ ]) can come to.  Each
 * operator can double their number. */
#define MAX_SET_TERMS 200

/* The most texts under full folding to which a sequence in a (?[ ]) is expanded,
 * and the most letters in all of them together if there are several.  One with
 * more stays a folded word. */
#define MAX_SET_TEXTS 1000
#define MAX_SET_TEXT_LETTERS 100000

/* The array of a folded word has a position for each letter, then these
 * elements.  Only nurex has them.  A word has more letters than any character
 * folds to, so no single character matches it. */
enum folded_word {
    WORD_STARTS,    /* The inversion list of what it can start with */
    WORD_FLAGS,     /* RExC_flags where it is written */
    WORD_ELEMENTS   /* How many there are */
};

/* Whether a (?[ ]), or an operand of one, has a part for single characters, as
 * far as the way it is written shows that.  What characters are in the operands
 * makes no difference, so [c] - [c] has one that is empty.  One without that
 * part has only sequences, or what an operator left of those, and its
 * complement has every character.
 *
 * A plain inversion list has SINGLES_SOME.  The order is such that '&' gives
 * the least of its operands, '|' the greatest, and a complement
 * SINGLES_ALL - x.  This is for lint, and for the least length of a set in a
 * (*fold_classes:...). */
enum regex_set_singles {
    SINGLES_NONE,
    SINGLES_SOME,
    SINGLES_ALL
};

/* The rules that the sequences in a (?[ ]), or in an operand of one, are under.
 * Where an operator has sequences under different rules on its two sides, they
 * are compared as the texts that they match, and the result has those texts. */
enum set_texts {
    SET_TEXTS_NONE,     /* There is no sequence */
    SET_TEXTS_FULL,     /* All are under /ii */
    SET_TEXTS_FULL_AA,  /* ... with /aa */
    SET_TEXTS_WHOLE     /* Some are not, or they differ */
};

struct resolved_regclass {
    SV *codepoints;
    SV *utf8_only;
    SV *locale_only;
    U32 posixl;
    U8 flags;
    bool invert;
    bool depends;
    bool locale;
    bool non_newline;
    bool folded_literal;
    UV codepoint;
    AV *multi_matches;  /* By length: a code point, an array of sequence
                         * members, or a reference to a wildcard sequence
                         * whose ends must fall between subject characters. */
    bool has_single_chars;
    SV *runtime_defns;
    SV *waiting;        /* With runtime_defns, the members that are tried after
                         * those names. See S_class_waiting_members(). */
    SV *taken;          /* With 'waiting', the letters that another arm matches
                         * instead of this class. See S_keep_taken_letters(). */
    SV *letters;        /* Under /i, the characters written in the class, for
                         * one that takes part in the rules for folds */
    SV *folded_letters; /* The Unicode subjects that match one scoped letter. */
    AV *excluded;       /* The sequences in an inverted class, which matches
                         * only where none of them does. Each is an array of
                         * code points. */
    AV *complements;    /* Each \P{} of a sequence, in a class that is not
                         * inverted. It is one more alternative, held as an
                         * array indexed by enum class_complement. */
    AV *required;       /* The same for an inverted class, which matches only
                         * where none of these \P{} does, so where what each
                         * is the complement of matches. */
    bool computed;      /* Under /i, no member of the class was written, or
                         * named by a \p{Name=...} that stands for it, so a
                         * literal made from it must not fold. */
    AV *locale_properties; /* Property operands of a locale-folded class. */
};

/* One thing that happens when a group runs: the \K, or the group nested
 * in it or called from it, that runs as well. Group 0 is the pattern. */
typedef struct {
    I32 from;            /* The group, or NO_GROUP */
    I32 to;              /* The other group, or RUNS_KEEP for a \K */
    U32 end;             /* Where a call written in a lookaround ends in
                            the source, else 0 */
} reg_group_use;
#define NO_GROUP  -1     /* In a (?(DEFINE)...), which does not run */
#define RUNS_KEEP -2

/* An alternative of a branch reset group that is being parsed */
typedef struct reg_reset_arm {
    struct reg_reset_arm *outer; /* The one around the branch reset */
    I32 first;           /* The first capture opened in it, if any is */
    I32 after;           /* The one after its last, once that is known */
} reg_reset_arm;

/* A (*COMMIT) or (*SKIP), called a cut here, acts on other starts than its
 * own. A m//g search for a pattern with a \G can begin before pos(), at a
 * start that cannot match, and how far before it begins is up to the
 * compiler. A cut that is reached there would let that choice decide the
 * result, so m//g refuses a pattern where a cut can be reached before a \G
 * was passed.
 *
 * This only matters where text can come before a \G, or where a \G is in a
 * lookbehind. No match of any other pattern begins before pos(), and the
 * search for it begins there.
 *
 * A cut directly before a \G acts as if it were written after it, so
 * /a(*COMMIT)\Gb/ is /a\G(*COMMIT)b/.
 *
 * A non-capturing group with one alternative and no quantifier is what is
 * in it, so /a(*COMMIT)(?:\Gb)/ is the same again. We call it a plain group.
 * An interpolated qr// is one. That a group is plain is known only at its
 * end, so what depends on the text on both sides of an edge of it waits
 * until then. An empty plain group is nothing, and what is on either side
 * of it is adjacent.
 *
 * Both compilers go through the pattern from left to right and keep this
 * record of it. It goes by what is written. An 'atom' or 'piece' below is
 * what a quantifier applies to, without and with that quantifier. */
typedef struct {
    /* What came before this point */
    bool text;            /* Something that can match text */
    bool passed;          /* A \G that lets a cut stand here */
    bool behind;          /* We are in a lookbehind */
    bool closed;          /* We are in a lookbehind or a negative lookaround.
                             A \G in it is no part of a match and lets no cut
                             stand in there */

    /* The atom or piece that was read last */
    bool passes;          /* Every way through it passes a \G */
    bool accepts;         /* An (*ACCEPT) in it can skip what follows */
    bool leads_past;      /* It is a plain group with a \G in its sequence,
                             which 'passes' is not true for if an (*ACCEPT)
                             is before the \G */
    bool gpos_first;      /* It begins with a \G, or with cuts and then a \G */
    bool only_cuts;       /* It has nothing but cuts, or is an empty plain
                             group */
    bool run_early;       /* The run below is reached before a \G was passed */
    U32 run;              /* How many cuts it ends with. Whether they are
                             directly before a \G is not known yet */
    U32 run_start;        /* Where that run starts in the old compiler's
                             program */

    /* The whole pattern so far */
    U32 gpos_count;       /* Each \G and call outside a (?(DEFINE)...). */
    U32 call_count;       /* If one of these changes, the atom has one. */
    bool seen_cut;
    bool gpos_after_text; /* Text can come before a \G, or one is in a
                             lookbehind */
    bool call_after_text; /* The same for a call, which may lead to a \G */
    bool early;           /* A cut can be reached before a \G was passed */
    bool adjacent;        /* A cut is directly before a \G */
    bool swap;            /* Write such a \G first. This is a reparse. */
    SV *early_calls;      /* An array of I32, the groups that can be called
                             before a \G was passed, or NULL */
    SV *closed_calls;     /* Those of them called where 'closed' is true, or
                             NULL */
    SV *moves;            /* An array of reg_cut_move for nurex, or NULL */
} reg_cut_rule;

/* A sequence of pieces. The fields say of it what the ones above say of an
 * atom. */
typedef struct reg_cut_sequence {
    bool passes;
    bool accepts;
    bool gpos_first;
    bool only_cuts;
    bool run_early;
    U32 run;
    U32 run_start;
} reg_cut_sequence;

/* A piece that begins with a \G, and how many cuts are directly before it.
 * Nurex keeps these until it knows whether the \G has to move. */
typedef struct {
    U32 piece;            /* The node of the piece */
    U32 cuts;
} reg_cut_move;

/* A group, and the point where it began, where each alternative starts */
typedef struct reg_cut_group {
    bool text;
    bool passed;
    bool behind;
    bool closed;
    bool passes;          /* Every alternative so far does */
    bool accepts;
    bool lookaround;
    bool negative;
    bool leads_past;      /* As above, for the last alternative */
    bool run_early;       /* An alternative ends with cuts that are reached
                             before a \G was passed */
    U32 arms;             /* How many alternatives it has so far */
} reg_cut_group;

struct RExC_state_t {
    struct nurex_tree *nurex;
    U32 *class_slots;   /* Open-addressed index into the current reg_data */
    U32 class_mask;
    U32 class_count;    /* Distinct shareable class entries */
    U32         flags;                  /* RXf_* are we folding, multilining? */
    U32         pm_flags;               /* PMf_* stuff from the calling PMOP */
    char        *precomp;               /* uncompiled string. */
    char        *precomp_end;           /* pointer to end of uncompiled string. */
    REGEXP      *rx_sv;                 /* The SV that is the regexp. */
    regexp      *rx;                    /* perl core regexp structure */
    regexp_internal     *rxi;           /* internal data for regexp object
                                           pprivate field */
    char        *start;                 /* Start of input for compile */
    char        *end;                   /* End of input for compile */
    char        *parse;                 /* Input-scan pointer. */
    char        *copy_start;            /* start of copy of input within
                                           constructed parse string */
    char        *save_copy_start;       /* Provides one level of saving
                                           and restoring 'copy_start' */
    char        *copy_start_in_input;   /* Position in input string
                                           corresponding to copy_start */
    regnode     *emit_start;            /* Start of emitted-code area */
    regnode_offset emit;                /* Code-emit pointer */
    I32         naughty;                /* How bad is this pattern? */
    bool        sawback;                /* Did we see \1, ...? */

    bool        utf8;           /* whether the pattern is utf8 or not */
    bool        orig_utf8;      /* whether the pattern was originally in utf8 */
                                /* XXX use this for future optimisation of case
                                 * where pattern must be upgraded to utf8. */
    bool        uni_semantics;  /* If a d charset modifier should use unicode
                                   rules, even if the pattern is not in
                                   utf8 */

    SSize_t     size;                   /* Number of regnode equivalents in
                                           pattern */
    Size_t      capacity;               /* Space for regnodes, excluding REG_MAGIC */
    Size_t      sets_depth;              /* Counts recursion depth of already-
                                           compiled regex set patterns */
    U32         seen;

    I32      parens_buf_size;           /* #slots malloced open/close_parens */
    regnode_offset *open_parens;        /* offsets to open parens */
    regnode_offset *close_parens;       /* offsets to close parens */
    HV          *paren_names;           /* Paren names */

    /* position beyond 'precomp' of the warning message furthest away from
     * 'precomp'.  During the parse, no warnings are raised for any problems
     * earlier in the parse than this position.  This works if warnings are
     * raised the first time a given spot is parsed, and if only one
     * independent warning is raised for any given spot */
    Size_t      latest_warn_offset;

    /* The same for the messages about what only looks like a POSIX class.
     * They wait until it is known that it isn't one, and by then there can be
     * a warning about something later in the bracketed class. */
    Size_t      latest_posix_warn_offset;

    /* Branch reset /(?|...|...)/ gives us two concepts of capture buffer id.
     * "Logical Parno" is the user visible view with branch reset taken into
     * account. "Parno" (or physical parno) is the actual capture buffers in
     * the pattern *NOT* taking into account branch reset. We also maintain
     * a map of "next" pointers which allow us to skip to the next physical
     * capture buffer with the same logical id, with 0 representing "none".
     *
     * As we compile we keep track of the two different counts using the
     * 'logical_npar' and 'npar' members, and we keep track of the upper bound
     * of both in 'total_par' and 'logical_total_par', we also populate
     * the 'logical_to_parno' map, which gives us the first physical parno
     * for a given logical parno, and the `parno_to_logical` array which gives
     * us the logical id for each physical parno. When compilation is
     * completed we construct the 'parno_to_logical_next' array from the
     * 'parno_to_logical' array. (We do not bother constructing it during
     * compilation as we do not need it, and we can construct it in O(N) time
     * once we are done, but would need more complicated logic during the
     * compile, because we want the next pointers to go from smallest to
     * largest, eg, left to right.)
     *
     * Logical: $1      $2  $3  $4    $2  $3    $2    $5
     * Physical: 1       2   3   4     5   6     7     8
     * Next:     0       5   6   0     7   0     0     0
     * Pattern /(a) (?| (b) (c) (d) | (e) (f) | (g) ) (h)/
     *
     * As much as possible the internals use and store the physical id of
     * of capture buffers. We decode the physical to the logical only when
     * we need to, for instance when someone use $2.
     *
     * Note that when branch reset is not used logical and physical are the
     * same and the next data would be all zero. So when branch reset is not
     * used we do not need to populate this data into the final regexp.
     *
     */
    I32         *logical_to_parno;        /* logical_parno to parno */
    I32         *parno_to_logical;        /* parno to logical_parno */
    I32         *parno_to_logical_next;   /* parno to next (greater value)
                                             parno with the same
                                             logical_parno as parno.*/
    I32         *logical_first;           /* logical_parno to the first
                                             capture with it in the current
                                             alternative of each enclosing
                                             branch reset, else in the
                                             pattern */

    I32         npar;                   /* Capture buffer count so far in the
                                           parse, (OPEN) plus one. ("par" 0 is
                                           the whole pattern)*/
    I32         logical_npar;           /* Logical version of npar */
    I32         total_par;              /* During initial parse, is either 0,
                                           or -1; the latter indicating a
                                           reparse is needed.  After that pass,
                                           it is what 'npar' became after the
                                           pass.  Hence, it being > 0 indicates
                                           we are in a reparse situation */
    I32         logical_total_par;      /* Logical version to total par */
    I32         nestroot;               /* root parens we are in - used by
                                           accept */
    I32         seen_zerolen;
    regnode     *end_op;                /* END node in program */
    bool        in_lookaround;
    I32         in_group;               /* The innermost capture group around
                                           this point, 0 for the pattern, or
                                           NO_GROUP */
    SV          *group_uses;            /* An array of reg_group_use, or NULL */
    reg_reset_arm *reset_arm;           /* The innermost one we are in */
    SV          *reset_arm_ends;        /* An array of I32, the 'after' of
                                           each arm in source order. The first
                                           pass finds them for the second. */
    U32         reset_arm_count;        /* Arms begun so far in this pass */
    reg_cut_rule cuts;                  /* See reg_cut_rule above */
    bool        clear_capture_mode;
    bool        in_branch_reset;        /* parsing inside (?|...) */
    bool        contains_locale;
    bool        recode_x_to_native;
    bool        in_multi_char_class;
    bool        in_generated_class;     /* Parsing the class (?[ ]) built */
    I32         recurse_count;          /* Number of recurse regops we have generated */
    regnode     **recurse;              /* Recurse regops */
    U8          *study_chunk_recursed;  /* bitmap of which subs we have moved
                                           through */
    U32         study_chunk_recursed_bytes;  /* bytes in bitmap */
    study_call  **study_calls;          /* Two for each group, for calls with
                                           and without a start class */
    U32         study_changes;          /* Changes to the program that can
                                           alter what a study finds */
    U32         study_class_changes;    /* Those that can only alter the start
                                           class it finds */
    U32         study_closes;           /* Times the study has set the last
                                           group closed, and has used it */
    U32         study_close_uses;
    int         code_index;             /* next code_blocks[] slot */
    struct reg_code_blocks *code_blocks;/* positions of literal (?{})
                                            within pattern */
    SSize_t     maxlen;                        /* minimum possible number of chars in string to match */
    scan_frame *frame_head;
    scan_frame *frame_last;
    U32         frame_count;
    bool        study_lookbehind;       /* The chunk being studied adds to the
                                           length of a lookbehind */
    SSize_t     gpos_base;              /* Most characters a match can take
                                           before the chunk being studied is
                                           first entered */
    SSize_t     gpos_max;               /* Most it can take before any \G seen
                                           by the study, or -1 for none */
    SSize_t     gpos_fixed;             /* What every match takes before a \G
                                           that it must pass, or -1 */
    U32         gpos_seen;              /* Number of \G seen by the study */
    U32         gpos_recursed;          /* Number of calls it has seen to a
                                           group from within the group */
    bool        gpos_ignore;            /* The part being studied is matched
                                           only where it is called */
    bool        seen_d_op;
    bool        strict;
    bool        lint;                   /* As strict, and refuse more.  Turned
                                           off once something is refused */
    SV         *lint_message;           /* What only 'lint' refuses the pattern
                                           for, if anything */
    struct lint_outline *outline;       /* The parts of the pattern, for 'lint'
                                           only.  See regcomp_lint.inc */
    bool        i_is_simple;    /* /i is simple folding, /ii full */
    bool        restart_for_folds; /* A parsed modifier changed earlier /i */
    bool        study_started;
    bool        in_fold_classes;
    bool        set_in_locale;  /* The (?[ ]) being read is under /l */
    bool        set_has_bang;   /* This set contains a ! operator. */
    bool        set_has_tilde;  /* It, or a set in it, has the operator '~' */
    bool        set_has_name;   /* It, or a class, has something other than
                                   written characters and ranges */
    bool        set_has_char;   /* This class has a written character */
    U8          set_texts;      /* One of enum set_texts */
    bool        set_operand_in_depends;  /* Set operand in lexical /d */
    AV         *warn_text;
    HV         *unlexed_names;
    SV          *runtime_code_qr;       /* qr with the runtime code blocks */
    bool        use_BRANCHJ;
    bool        have_flattened;
    bool        unsafe_flatten;
    bool        sWARN_EXPERIMENTAL__VLB;
    bool        sWARN_EXPERIMENTAL__REGEX_SETS;
    /* DEBUGGING only fields, keep these LAST so that we do not
     * have any weirdness with static builds.
     *
     * We include these if we are building a DEBUGGING perl OR if we
     * are not using dynamic linking (USE_DYNAMIC_LOADING).
     *
     * See GH Issue #21558 and also ba6e2c38aafc23cf114f3ba0d0ff3baead34328b
     */
#if defined(DEBUGGING) || !defined(USE_DYNAMIC_LOADING)
    I32         lastnum;
    const char  *lastparse;
    AV          *paren_name_list;       /* idx -> name */
    SV          *mysv1;
    SV          *mysv2;
    U32         study_chunk_recursed_count;
#endif
};

/* Take a reference to sv for the compiled regexp to keep. The compiler can
 * have made sv as a mortal, and it stays on the temps stack until the
 * statement ends. A thread created before then copies the flags of sv but not
 * the temps stack, so the TEMP flag has to go now. Evaluates sv twice. */
#define REG_KEEP_SV(sv) (SvTEMP_off(sv), SvREFCNT_inc_simple_NN(sv))

#define RExC_study_lookbehind (pRExC_state->study_lookbehind)
#define RExC_study_calls        (pRExC_state->study_calls)
#define RExC_study_changes      (pRExC_state->study_changes)
#define RExC_study_class_changes (pRExC_state->study_class_changes)
#define RExC_study_closes       (pRExC_state->study_closes)
#define RExC_study_close_uses   (pRExC_state->study_close_uses)
#define RExC_gpos_base  (pRExC_state->gpos_base)
#define RExC_gpos_max   (pRExC_state->gpos_max)
#define RExC_gpos_fixed (pRExC_state->gpos_fixed)
#define RExC_gpos_seen  (pRExC_state->gpos_seen)
#define RExC_gpos_recursed (pRExC_state->gpos_recursed)
#define RExC_gpos_ignore (pRExC_state->gpos_ignore)

#ifdef DEBUGGING
#define RExC_lastparse  (pRExC_state->lastparse)
#define RExC_lastnum    (pRExC_state->lastnum)
#define RExC_paren_name_list    (pRExC_state->paren_name_list)
#define RExC_study_chunk_recursed_count    (pRExC_state->study_chunk_recursed_count)
#define RExC_mysv       (pRExC_state->mysv1)
#define RExC_mysv1      (pRExC_state->mysv1)
#define RExC_mysv2      (pRExC_state->mysv2)
#endif

#define RExC_flags      (pRExC_state->flags)
#define RExC_pm_flags   (pRExC_state->pm_flags)
#define RExC_precomp    (pRExC_state->precomp)
#define RExC_copy_start_in_input (pRExC_state->copy_start_in_input)
#define RExC_copy_start_in_constructed  (pRExC_state->copy_start)
#define RExC_save_copy_start_in_constructed  (pRExC_state->save_copy_start)
#define RExC_precomp_end (pRExC_state->precomp_end)
#define RExC_rx_sv      (pRExC_state->rx_sv)
#define RExC_rx         (pRExC_state->rx)
#define RExC_rxi        (pRExC_state->rxi)
#define RExC_start      (pRExC_state->start)
#define RExC_end        (pRExC_state->end)
#define RExC_parse      (pRExC_state->parse)
#define RExC_latest_warn_offset (pRExC_state->latest_warn_offset )
#define RExC_latest_posix_warn_offset (pRExC_state->latest_posix_warn_offset)
#define RExC_seen_d_op (pRExC_state->seen_d_op) /* Seen something that differs
                                                   under /d from /u ? */

#define RExC_emit       (pRExC_state->emit)
#define RExC_emit_start (pRExC_state->emit_start)
#define RExC_sawback    (pRExC_state->sawback)
#define RExC_seen       (pRExC_state->seen)
#define RExC_size       (pRExC_state->size)
#define RExC_capacity   (pRExC_state->capacity)
#define RExC_maxlen        (pRExC_state->maxlen)
#define RExC_logical_npar           (pRExC_state->logical_npar)
#define RExC_logical_total_parens   (pRExC_state->logical_total_par)
#define RExC_logical_to_parno       (pRExC_state->logical_to_parno)
#define RExC_parno_to_logical       (pRExC_state->parno_to_logical)
#define RExC_parno_to_logical_next  (pRExC_state->parno_to_logical_next)
#define RExC_logical_first          (pRExC_state->logical_first)
#define RExC_npar       (pRExC_state->npar)
/* The most capture groups that a pattern can have.  RExC_npar is one more than
 * the number of groups so far, and has to stay below U16_MAX. */
#define MAX_CAPTURE_GROUPS      (U16_MAX - 2)
#define RExC_total_parens       (pRExC_state->total_par)
#define RExC_parens_buf_size    (pRExC_state->parens_buf_size)
#define RExC_nestroot   (pRExC_state->nestroot)
#define RExC_seen_zerolen       (pRExC_state->seen_zerolen)
#define RExC_utf8       (pRExC_state->utf8)
#define RExC_uni_semantics      (pRExC_state->uni_semantics)
#define RExC_orig_utf8  (pRExC_state->orig_utf8)
#define RExC_open_parens        (pRExC_state->open_parens)
#define RExC_close_parens       (pRExC_state->close_parens)
#define RExC_end_op     (pRExC_state->end_op)
#define RExC_paren_names        (pRExC_state->paren_names)
#define RExC_recurse    (pRExC_state->recurse)
#define RExC_recurse_count      (pRExC_state->recurse_count)
#define RExC_sets_depth         (pRExC_state->sets_depth)
#define RExC_study_chunk_recursed        (pRExC_state->study_chunk_recursed)
#define RExC_study_chunk_recursed_bytes  \
                                   (pRExC_state->study_chunk_recursed_bytes)
#define RExC_in_lookaround      (pRExC_state->in_lookaround)
#define RExC_in_group           (pRExC_state->in_group)
#define RExC_cuts               (pRExC_state->cuts)
/* Text can come before a \G, or a \G can be in a lookbehind */
#define RExC_text_before_gpos                                               \
    (RExC_cuts.gpos_after_text                                              \
     || (RExC_cuts.call_after_text && (RExC_seen & REG_GPOS_SEEN)))
#define RExC_clear_capture_mode (pRExC_state->clear_capture_mode)
#define RExC_in_branch_reset    (pRExC_state->in_branch_reset)
#define RExC_contains_locale    (pRExC_state->contains_locale)
#define RExC_recode_x_to_native (pRExC_state->recode_x_to_native)

#ifdef EBCDIC
#  define SET_recode_x_to_native(x)                                         \
                    STMT_START { RExC_recode_x_to_native = (x); } STMT_END
#else
#  define SET_recode_x_to_native(x) NOOP
#endif

#define RExC_in_multi_char_class (pRExC_state->in_multi_char_class)
#define RExC_in_generated_class (pRExC_state->in_generated_class)
#define RExC_frame_head (pRExC_state->frame_head)
#define RExC_frame_last (pRExC_state->frame_last)
#define RExC_frame_count (pRExC_state->frame_count)
#define RExC_strict (pRExC_state->strict)
#define RExC_lint (pRExC_state->lint)

/* 0, or 1 under "use re 'strict'", or 2 under "use re 'lint'" */
#define RExC_strict_level ((U8) (RExC_strict + RExC_lint))
#define RExC_i_is_simple (pRExC_state->i_is_simple)
#define RExC_study_started      (pRExC_state->study_started)
#define RExC_warn_text (pRExC_state->warn_text)
#define RExC_in_fold_classes   (pRExC_state->in_fold_classes)
#define RExC_set_in_locale     (pRExC_state->set_in_locale)
#define RExC_set_has_tilde     (pRExC_state->set_has_tilde)
#define RExC_set_has_name      (pRExC_state->set_has_name)
#define RExC_set_has_char      (pRExC_state->set_has_char)
#define RExC_set_texts         (pRExC_state->set_texts)
#define RExC_set_operand_in_depends (pRExC_state->set_operand_in_depends)
#define RExC_use_BRANCHJ        (pRExC_state->use_BRANCHJ)
#define RExC_have_flattened          (pRExC_state->have_flattened)
#define RExC_unsafe_flatten          (pRExC_state->unsafe_flatten)
#define RExC_warned_WARN_EXPERIMENTAL__VLB (pRExC_state->sWARN_EXPERIMENTAL__VLB)
#define RExC_warned_WARN_EXPERIMENTAL__REGEX_SETS (pRExC_state->sWARN_EXPERIMENTAL__REGEX_SETS)
#define RExC_unlexed_names (pRExC_state->unlexed_names)


/***********************************************************************/
/* UTILITY MACROS FOR ADVANCING OR SETTING THE PARSE "CURSOR" RExC_parse
 *
 * All of these macros depend on the above RExC_ accessor macros, which
 * in turns depend on a variable pRExC_state being in scope where they
 * are used. This is the standard regexp parser context variable which is
 * passed into every non-trivial parse function in this file.
 *
 * Note that the UTF macro is itself a wrapper around RExC_utf8, so all
 * of the macros which do not take an argument will operate on the
 * pRExC_state structure *only*.
 *
 * Please do NOT modify RExC_parse without using these macros. In the
 * future these macros will be extended for enhanced debugging and trace
 * output during the parse process.
 */

/* RExC_parse_advance(count)
 *
 * Increment RExC_parse to point at the next codepoint, when we *know* that the
 * correct byte count is in the passed parameter */
#define RExC_parse_advance(count) STMT_START {          \
    RExC_parse += count;                                \
} STMT_END

/* RExC_parse_incf(flag)
 *
 * Increment RExC_parse to point at the next codepoint, while doing
 * the right thing depending on whether we are parsing UTF-8 strings
 * or not. The 'flag' argument determines if content is UTF-8 or not,
 * intended for cases where this is NOT governed by the UTF macro.
 *
 * Use RExC_parse_inc() if UTF-8ness is controlled by the UTF macro.
 *
 * WARNING: Does NOT take into account RExC_end; it is the callers
 * responsibility to make sure there are enough octets left in
 * RExC_parse to ensure that when processing UTF-8 we would not read
 * past the end of the string.
 */
#define RExC_parse_incf(flag) STMT_START {              \
    RExC_parse += (flag) ? UTF8SKIP(RExC_parse) : 1;    \
} STMT_END

/* RExC_parse_inc_safef(flag)
 *
 * Safely increment RExC_parse to point at the next codepoint,
 * doing the right thing depending on whether we are parsing
 * UTF-8 strings or not and NOT reading past the end of the buffer.
 * The 'flag' argument determines if content is UTF-8 or not,
 * intended for cases where this is NOT governed by the UTF macro.
 *
 * Use RExC_parse_safe() if UTF-8ness is controlled by the UTF macro.
 *
 * NOTE: Will NOT read past RExC_end when content is UTF-8.
 */
#define RExC_parse_inc_safef(flag) STMT_START {                     \
    RExC_parse += (flag) ? UTF8_SAFE_SKIP(RExC_parse,RExC_end) : 1; \
} STMT_END

/* RExC_parse_inc()
 *
 * Increment RExC_parse to point at the next codepoint,
 * doing the right thing depending on whether we are parsing
 * UTF-8 strings or not.
 *
 * WARNING: Does NOT take into account RExC_end, it is the callers
 * responsibility to make sure there are enough octets left in
 * RExC_parse to ensure that when processing UTF-8 we would not read
 * past the end of the string.
 *
 * NOTE: whether we are parsing UTF-8 or not is determined by the
 * UTF macro which is defined as cBOOL(RExC_parse_utf8), thus this
 * macro operates on the pRExC_state structure only.
 */
#define RExC_parse_inc() RExC_parse_incf(UTF)

/* RExC_parse_inc_safe()
 *
 * Safely increment RExC_parse to point at the next codepoint,
 * doing the right thing depending on whether we are parsing
 * UTF-8 strings or not and NOT reading past the end of the buffer.
 *
 * NOTE: whether we are parsing UTF-8 or not is determined by the
 * UTF macro which is defined as cBOOL(RExC_parse_utf8), thus this
 * macro operates on the pRExC_state structure only.
 */
#define RExC_parse_inc_safe() RExC_parse_inc_safef(UTF)

/* RExC_parse_inc_utf8()
 *
 * Increment RExC_parse to point at the next utf8 codepoint,
 * assumes content is UTF-8.
 *
 * WARNING: Does NOT take into account RExC_end; it is the callers
 * responsibility to make sure there are enough octets left in RExC_parse
 * to ensure that when processing UTF-8 we would not read past the end
 * of the string.
 */
#define RExC_parse_inc_utf8() STMT_START {  \
    RExC_parse += UTF8SKIP(RExC_parse);     \
} STMT_END

/* RExC_parse_inc_if_char()
 *
 * Increment RExC_parse to point at the next codepoint, if and only
 * if the current parse point is NOT a NULL, while doing the right thing
 * depending on whether we are parsing UTF-8 strings or not.
 *
 * WARNING: Does NOT take into account RExC_end, it is the callers
 * responsibility to make sure there are enough octets left in RExC_parse
 * to ensure that when processing UTF-8 we would not read past the end
 * of the string.
 *
 * NOTE: whether we are parsing UTF-8 or not is determined by the
 * UTF macro which is defined as cBOOL(RExC_parse_utf8), thus this
 * macro operates on the pRExC_state structure only.
 */
#define RExC_parse_inc_if_char() STMT_START {         \
    RExC_parse += SKIP_IF_CHAR(RExC_parse,RExC_end);  \
} STMT_END

/* RExC_parse_inc_by(n_octets)
 *
 * Increment the parse cursor by the number of octets specified by
 * the 'n_octets' argument.
 *
 * NOTE: Does NOT check ANY constraints. It is the callers responsibility
 * that this will not move past the end of the string, or leave the
 * pointer in the middle of a UTF-8 sequence.
 *
 * Typically used to advanced past previously analyzed content.
 */
#define RExC_parse_inc_by(n_octets) STMT_START {  \
    RExC_parse += (n_octets);                     \
} STMT_END

/* RExC_parse_set(to_ptr)
 *
 * Sets the RExC_parse pointer to the pointer specified by the 'to'
 * argument. No validation whatsoever is performed on the to pointer.
 */
#define RExC_parse_set(to_ptr) STMT_START { \
    RExC_parse = (to_ptr);                  \
} STMT_END

/**********************************************************************/

/* Heuristic check on the complexity of the pattern: if TOO_NAUGHTY, we set
 * a flag to disable back-off on the fixed/floating substrings - if it's
 * a high complexity pattern we assume the benefit of avoiding a full match
 * is worth the cost of checking for the substrings even if they rarely help.
 */
#define RExC_naughty    (pRExC_state->naughty)
#define TOO_NAUGHTY (10)
#define MARK_NAUGHTY(add) \
    if (RExC_naughty < TOO_NAUGHTY) \
        RExC_naughty += (add)
#define MARK_NAUGHTY_EXP(exp, add) \
    if (RExC_naughty < TOO_NAUGHTY) \
        RExC_naughty += RExC_naughty / (exp) + (add)

#define isNON_BRACE_QUANTIFIER(c)   ((c) == '*' || (c) == '+' || (c) == '?')
#define isQUANTIFIER(s,e)  (   isNON_BRACE_QUANTIFIER(*s)                      \
                            || ((*s) == '{' && regcurly(s, e, NULL)))

/*
 * Flags to be passed up.
 */
#define HASWIDTH        0x01    /* Known to not match null strings, could match
                                   non-null ones. */
#define SIMPLE          0x02    /* Exactly one character wide */
#define CAPTURE_MODE_OVERRIDE 0x04 /* Group changes its enclosing mode */
#define POSTPONED       0x08    /* (?1),(?&name), (??{...}) or similar */
#define TRYAGAIN        0x10    /* Weeded out a declaration. */
#define RESTART_PARSE   0x20    /* Need to redo the parse */
#define NEED_UTF8       0x40    /* In conjunction with RESTART_PARSE, need to
                                   calculate sizes as UTF-8 */
#define ONLY_START_ANCHOR 0x80 /* Just a ^ or \A, maybe in plain groups */
#define NOT_A_TEST      0x200   /* Has a capture group, a code block, or in a
                                   lookaround a call or a verb.  Matching it
                                   again in the same place can make a
                                   difference. */
#define HAS_VERB        0x400   /* Has a verb that is not in a lookaround */

/* What a construct tells the one around it about its text and count */
#define COUNT_FLAGS     (HASWIDTH|POSTPONED|NOT_A_TEST|HAS_VERB)

#define REG_NODE_NUM(x) ((x) ? (int)((x)-RExC_emit_start) : -1)

/* whether trie related optimizations are enabled */
#if PERL_ENABLE_EXTENDED_TRIE_OPTIMISATION
#define TRIE_STUDY_OPT
#define FULL_TRIE_STUDY
#define TRIE_STCLASS
#endif

/* About the term "restudy" and the var "restudied" and the defines
 * "SCF_TRIE_RESTUDY" and "SCF_TRIE_DOING_RESTUDY": All of these relate to
 * doing multiple study_chunk() calls over the same set of opcodes for* the
 * purpose of enhanced TRIE optimizations.
 *
 * Specifically, when TRIE_STUDY_OPT is defined, and it is defined in normal
 * builds, (see above), during compilation SCF_TRIE_RESTUDY may be enabled
 * which then causes the Perl_re_op_compile() to then call the optimizer
 * S_study_chunk() a second time to perform additional optimizations,
 * including the aho_corasick startclass optimization.
 * This additional pass will only happen once, which is managed by the
 * 'restudied' variable in Perl_re_op_compile().
 *
 * When this second pass is under way the flags passed into study_chunk() will
 * include SCF_TRIE_DOING_RESTUDY and this flag is and must be cascaded down
 * to any recursive calls to S_study_chunk().
 *
 * IMPORTANT: Any logic in study_chunk() that emits warnings should check that
 * the SCF_TRIE_DOING_RESTUDY flag is NOT set in 'flags', or the warning may
 * be produced twice.
 *
 * See commit 07be1b83a6b2d24b492356181ddf70e1c7917ae3 and
 * 688e03912e3bff2d2419c457d8b0e1bab3eb7112 for more details.
 */


#define PBYTE(u8str,paren) ((U8*)(u8str))[(paren) >> 3]
#define PBITVAL(paren) (1 << ((paren) & 7))
#define PAREN_OFFSET(depth) \
    (RExC_study_chunk_recursed + (depth) * RExC_study_chunk_recursed_bytes)
#define PAREN_TEST(depth, paren) \
    (PBYTE(PAREN_OFFSET(depth), paren) & PBITVAL(paren))
#define PAREN_SET(depth, paren) \
    (PBYTE(PAREN_OFFSET(depth), paren) |= PBITVAL(paren))
#define PAREN_UNSET(depth, paren) \
    (PBYTE(PAREN_OFFSET(depth), paren) &= ~PBITVAL(paren))
/* One more row, for the groups that were entered at an unlimited distance
 * from the start of the match. Used to find a \G */
#define PAREN_FAR_ROW   RExC_total_parens

/* A pattern compiled under 'use bytes' is octets, so it never becomes UTF-8 */
#define REQUIRE_UTF8(flagp) STMT_START {                                   \
                                     if (!UTF) {                           \
                                         assert(! IN_BYTES);               \
                                         *flagp = RESTART_PARSE|NEED_UTF8; \
                                         return 0;                         \
                                     }                                     \
                             } STMT_END

/* /u is to be chosen if we are supposed to use Unicode rules, or if the
 * pattern is in UTF-8.  This latter condition is in case the outermost rules
 * are locale.  See GH #17278 */
#define toUSE_UNI_CHARSET_NOT_DEPENDS (RExC_uni_semantics || UTF)

/* A property or named escape only changes the pattern when read under /d.
 * A set evaluates its operands with Unicode rules even in that scope. */
#define SWITCHES_TO_UNI_RULES (DEPENDS_SEMANTICS || RExC_set_operand_in_depends)

/* Change from /d into /u rules, and restart the parse.  A group with rules of
 * its own keeps them.  RExC_uni_semantics is a flag that indicates we need to
 * override /d with /u as a result of something in the pattern.  It should
 * only be used in regards to calling set_regex_charset() or
 * get_regex_charset() */
#define REQUIRE_UNI_RULES_IF(condition, flagp, restart_retval)              \
    STMT_START {                                                            \
            if (condition) {                                                \
                if (DEPENDS_SEMANTICS) {                                    \
                    set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);  \
                }                                                           \
                RExC_uni_semantics = true;                                  \
                if (RExC_seen_d_op && LIKELY(! IN_PARENS_PASS)) {           \
                    /* No need to restart the parse if we haven't seen      \
                     * anything that differs between /u and /d, and no need \
                     * to restart immediately if we're going to reparse     \
                     * anyway to count parens */                            \
                    *flagp |= RESTART_PARSE;                                \
                    return restart_retval;                                  \
                }                                                           \
            }                                                               \
    } STMT_END

#define REQUIRE_UNI_RULES(flagp, retval) \
    REQUIRE_UNI_RULES_IF(SWITCHES_TO_UNI_RULES, flagp, retval)

/* Hooks for the tree compiler in the code it shares with the existing
 * compiler.
 *
 * NUREX_ACTIVE: is the tree compiler parsing this pattern?
 * NUREX_SELECTED: does this engine compile with the tree compiler?
 * NUREX_NOTE_SPELLING: mark source spans for the DEBUGGING displays.
 * REQUIRE_UNI_RULES_OR_PROMOTE: as REQUIRE_UNI_RULES, but the tree
 *   compiler never restarts. It notes the switch and converts the nodes
 *   it has already parsed under /d when the parse is complete. */
#define NUREX_ACTIVE(state)     cBOOL((state)->nurex)
#define NUREX_SELECTED(engine)                                              \
    cBOOL((engine)->flags & REGEXP_ENGINEf_NUREX)
#define REQUIRE_UNI_RULES_OR_PROMOTE_IF(condition, flagp, restart_retval)   \
    STMT_START {                                                            \
        if (! NUREX_ACTIVE(pRExC_state))                                    \
            REQUIRE_UNI_RULES_IF(condition, flagp, restart_retval);         \
        else if (condition)                                                 \
            nurex_note_unicode_promotion(pRExC_state);                      \
    } STMT_END
#define REQUIRE_UNI_RULES_OR_PROMOTE(flagp, retval) \
    REQUIRE_UNI_RULES_OR_PROMOTE_IF(SWITCHES_TO_UNI_RULES, flagp, retval)
#ifdef DEBUGGING
#  define NUREX_NOTE_SPELLING(state, start, end, kind)                      \
    nurex_note_spelling(state, start, end, kind)
#else
#  define NUREX_NOTE_SPELLING(state, start, end, kind)                      \
    STMT_START { PERL_UNUSED_VAR(start); } STMT_END
#endif
#define NUREX_NOTE_IGNORED(state, start, end, extended)                     \
    NUREX_NOTE_SPELLING(state, start, end,                                  \
                        (extended) ? NU_X_SPACE : NU_INLINE_COMMENT)

#define REQUIRE_BRANCHJ(flagp, restart_retval)                              \
    STMT_START {                                                            \
                RExC_use_BRANCHJ = 1;                                       \
                *flagp |= RESTART_PARSE;                                    \
                return restart_retval;                                      \
    } STMT_END

/* Until we have completed the parse, we leave RExC_total_parens at 0 or
 * less.  After that, it must always be positive, because the whole re is
 * considered to be surrounded by virtual parens.  Setting it to negative
 * indicates there is some construct that needs to know the actual number of
 * parens to be properly handled.  And that means an extra pass will be
 * required after we've counted them all */
#define ALL_PARENS_COUNTED (RExC_total_parens > 0)
#define REQUIRE_PARENS_PASS                                                 \
    STMT_START {  /* No-op if have completed a pass */                      \
                    if (! ALL_PARENS_COUNTED) RExC_total_parens = -1;       \
    } STMT_END
#define IN_PARENS_PASS (RExC_total_parens < 0)


/* This is used to return failure (zero) early from the calling function if
 * various flags in 'flags' are set.  Two flags always cause a return:
 * 'RESTART_PARSE' and 'NEED_UTF8'.   'extra' can be used to specify any
 * additional flags that should cause a return; 0 if none.  If the return will
 * be done, '*flagp' is first set to be all of the flags that caused the
 * return. */
#define RETURN_FAIL_ON_RESTART_OR_FLAGS(flags,flagp,extra)                  \
    STMT_START {                                                            \
            if ((flags) & (RESTART_PARSE|NEED_UTF8|(extra))) {              \
                *(flagp) = (flags) & (RESTART_PARSE|NEED_UTF8|(extra));     \
                return 0;                                                   \
            }                                                               \
    } STMT_END

#define MUST_RESTART(flags) ((flags) & (RESTART_PARSE))

#define RETURN_FAIL_ON_RESTART(flags,flagp)                                 \
                        RETURN_FAIL_ON_RESTART_OR_FLAGS( flags, flagp, 0)
#define RETURN_FAIL_ON_RESTART_FLAGP(flagp)                                 \
                                    if (MUST_RESTART(*(flagp))) return 0

/* This converts the named class defined in regcomp.h to its equivalent class
 * number defined in handy.h. */
#define namedclass_to_classnum(class)  ((int) ((class) / 2))
#define classnum_to_namedclass(classnum)  ((classnum) * 2)

#define invlist_union_complement_2nd_(a, b, output) \
                        invlist_union_maybe_complement_2nd_(a, b, TRUE, output)
#define invlist_intersection_complement_2nd_(a, b, output) \
                 invlist_intersection_maybe_complement_2nd_(a, b, TRUE, output)

/* We add a marker if we are deferring expansion of a property that is both
 * 1) potentially user-defined; and
 * 2) could also be an official Unicode property.
 *
 * Without this marker, any deferred expansion can only be for a user-defined
 * one.  This marker shouldn't conflict with any that could be in a legal name,
 * and is appended to its name to indicate this.  There is a string and
 * character form */
#define DEFERRED_COULD_BE_OFFICIAL_MARKERs  "~"
#define DEFERRED_COULD_BE_OFFICIAL_MARKERc  '~'

/* What is infinity for optimization purposes */
#define OPTIMIZE_INFTY  SSize_t_MAX

/* About scan_data_t.

  During optimisation we recurse through the regexp program performing
  various inplace (keyhole style) optimisations. In addition study_chunk
  and scan_commit populate this data structure with information about
  what strings MUST appear in the pattern. We look for the longest
  string that must appear at a fixed location, and we look for the
  longest string that may appear at a floating location. So for instance
  in the pattern:

    /FOO[xX]A.*B[xX]BAR/

  Both 'FOO' and 'A' are fixed strings. Both 'B' and 'BAR' are floating
  strings (because they follow a .* construct). study_chunk will identify
  both FOO and BAR as being the longest fixed and floating strings respectively.

  The strings can be composites, for instance

     /(f)(o)(o)/

  will result in a composite fixed substring 'foo'.

  For each string some basic information is maintained:

  - min_offset
    This is the position the string must appear at, or not before.
    It also implicitly (when combined with minlenp) tells us how many
    characters must match before the string we are searching for.
    Likewise when combined with minlenp and the length of the string it
    tells us how many characters must appear after the string we have
    found.

  - max_offset
    Only used for floating strings. This is the rightmost point that
    the string can appear at. If set to OPTIMIZE_INFTY it indicates that the
    string can occur infinitely far to the right.
    For fixed strings, it is equal to min_offset.

  - minlenp
    A pointer to the minimum number of characters of the pattern that the
    string was found inside. This is important as in the case of positive
    lookahead or positive lookbehind we can have multiple patterns
    involved. Consider

    /(?=FOO).*F/

    The minimum length of the pattern overall is 3, the minimum length
    of the lookahead part is 3, but the minimum length of the part that
    will actually match is 1. So 'FOO's minimum length is 3, but the
    minimum length for the F is 1. This is important as the minimum length
    is used to determine offsets in front of and behind the string being
    looked for.  Since strings can be composites this is the length of the
    pattern at the time it was committed with a scan_commit. Note that
    the length is calculated by study_chunk, so that the minimum lengths
    are not known until the full pattern has been compiled, thus the
    pointer to the value.

  - lookbehind

    In the case of lookbehind the string being searched for can be
    offset past the start point of the final matching string.
    If this value was just blithely removed from the min_offset it would
    invalidate some of the calculations for how many chars must match
    before or after (as they are derived from min_offset and minlen and
    the length of the string being searched for).
    When the final pattern is compiled and the data is moved from the
    scan_data_t structure into the regexp structure the information
    about lookbehind is factored in, with the information that would
    have been lost precalculated in the end_shift field for the
    associated string.

  The fields pos_min and pos_delta are used to store the minimum offset
  and the delta to the maximum offset at the current point in the pattern.

*/

struct scan_data_substrs {
    SV      *str;       /* longest substring found in pattern */
    SSize_t min_offset; /* earliest point in string it can appear */
    SSize_t max_offset; /* latest point in string it can appear */
    SSize_t *minlenp;   /* pointer to the minlen relevant to the string */
    SSize_t lookbehind; /* is the pos of the string modified by LB */
    I32 flags;          /* per substring SF_* and SCF_* flags */
};

/* this is typedef'ed in perl.h */
struct scan_data_t {
    /*I32 len_min;      unused */
    /*I32 len_delta;    unused */
    SSize_t pos_min;
    SSize_t pos_delta;
    SV *last_found;
    SSize_t last_end;       /* min value, <0 unless valid. */
    SSize_t last_start_min;
    SSize_t last_start_max;
    U8      cur_is_floating; /* whether the last_* values should be set as
                              * the next fixed (0) or floating (1)
                              * substring */

    /* [0] is longest fixed substring so far, [1] is longest float so far */
    struct scan_data_substrs  substrs[2];

    I32 flags;             /* common SF_* and SCF_* flags */
    SSize_t *last_closep;
    regnode **last_close_opp; /* pointer to pointer to last CLOSE regop
                                 seen. DO NOT DEREFERENCE the regnode
                                 pointer - the op may have been optimized
                                 away */
    regnode_ssc *start_class;
    const regnode *last_exact; /* Final literal of a fixed-width branch,
                                  valid until the branches are rewritten */

    /* The least width that study_chunk() returns allows for an (*ACCEPT).
     * These keep its two parts separate, since what follows adds to the
     * first only. */
    SSize_t pass_min;     /* the least width on the way to the end */
    SSize_t accept_min;   /* the least width up to an (*ACCEPT), or
                             OPTIMIZE_INFTY */
};

/*
 * Forward declarations for pregcomp()'s friends.
 */

static const scan_data_t zero_scan_data = {
    0, 0, NULL, 0, 0, 0, 0,
    {
        { NULL, 0, 0, 0, 0, 0 },
        { NULL, 0, 0, 0, 0, 0 },
    },
    0, NULL, NULL, NULL, NULL, 0, 0
};


/* Flags for studying.
 *
 * The SF_  (scan)        flags are for the scan_data_t->data field.
 * The SCF_ (study_chunk) flags are mainly for the flags parameter
 *                        to Perl_study_chunk(), but some can also be used
 *                        in scan_data_t->data, which is why they share a
 *                        common bit space.
 */

#define SF_BEFORE_SEOL          0x0001
#define SF_BEFORE_MEOL          0x0002
#define SF_BEFORE_EOL           (SF_BEFORE_SEOL|SF_BEFORE_MEOL)
#define SF_HAS_VERB             0x0004 /* Stop deriving search hints past a verb */
#define SF_HAS_KEEPS            0x0008
#define SF_HAS_GPOS             0x0010

#define SF_UNFOLDED_MULTI       0x0020 /* A fold may widen this chunk at runtime. */
#define SF_IS_INF               0x0040
#define SF_HAS_PAR              0x0080
#define SF_IN_PAR               0x0100
#define SF_HAS_EVAL             0x0200

/* Flags inherited from nested subpatterns during study. */
#define SF_SUBPATTERN_FLAGS     (SF_HAS_EVAL|SF_HAS_VERB|SF_HAS_KEEPS|SF_HAS_GPOS)


/* SCF_DO_SUBSTR is the flag that tells the regexp analyzer to track the
 * longest substring in the pattern. When it is not set the optimiser keeps
 * track of position, but does not keep track of the actual strings seen,
 *
 * So for instance /foo/ will be parsed with SCF_DO_SUBSTR being true, but
 * /foo/i will not.
 *
 * Similarly, /foo.*(blah|erm|huh).*fnorble/ will have "foo" and "fnorble"
 * parsed with SCF_DO_SUBSTR on, but while processing the (...) it will be
 * turned off because of the alternation (BRANCH). */
#define SCF_DO_SUBSTR           0x0400

#define SCF_DO_STCLASS_AND      0x0800
#define SCF_DO_STCLASS_OR       0x1000
#define SCF_DO_STCLASS          (SCF_DO_STCLASS_AND|SCF_DO_STCLASS_OR)

/* Maximum number of WHILEM nodes that can use the super-linear cache. */
#define SLC_MAX_WHILEM_NODES 30

/* SCF_WHILEM_VISITED_POS indicates to study_chunk() that either its
 * caller is a CURLYX/WHILEM of a type which allows inner CURLYX/WHILEMs
 * to partake in the super-linear cache, or that there is no enclosing
 * CURLYX. See L<perlreguts/The super-linear cache> for more details.
 */
#define SCF_WHILEM_VISITED_POS  0x2000

#define SCF_TRIE_RESTUDY        0x4000 /* Need to do restudy in study_chunk()?
                                          Search for "restudy" in this file
                                          to find a detailed explanation.*/
#define SCF_SEEN_ACCEPT         0x8000
#define SCF_TRIE_DOING_RESTUDY 0x10000 /* Are we in restudy right now?
                                          Search for "restudy" in this file
                                          to find a detailed explanation. */
#define SCF_IN_DEFINE          0x20000



#define UTF RExC_utf8

/* The enums for all these are ordered so things work out correctly */
#define LOC (get_regex_charset(RExC_flags) == REGEX_LOCALE_CHARSET)
#define DEPENDS_SEMANTICS (get_regex_charset(RExC_flags)                    \
                                                     == REGEX_DEPENDS_CHARSET)
#define UNI_SEMANTICS (get_regex_charset(RExC_flags) == REGEX_UNICODE_CHARSET)
#define AT_LEAST_UNI_SEMANTICS (get_regex_charset(RExC_flags)                \
                                                     >= REGEX_UNICODE_CHARSET)
#define ASCII_RESTRICTED (get_regex_charset(RExC_flags)                      \
                                            == REGEX_ASCII_RESTRICTED_CHARSET)
#define AT_LEAST_ASCII_RESTRICTED (get_regex_charset(RExC_flags)             \
                                            >= REGEX_ASCII_RESTRICTED_CHARSET)
#define ASCII_FOLD_RESTRICTED (get_regex_charset(RExC_flags)                 \
                                        == REGEX_ASCII_MORE_RESTRICTED_CHARSET)

#define FOLD cBOOL(RExC_flags & RXf_PMf_FOLD)

/* Case folding that takes one character to one character is in force. This is
 * so for /i, but not /ii, when perl was started with PERL_FOLD_II=1. */
#define FOLD_SIMPLE                                                         \
    (   RExC_i_is_simple                                                    \
     && (RExC_flags & (RXf_PMf_FOLD|RXf_PMf_FOLD_FULL)) == RXf_PMf_FOLD)

/* A class whose members are written is the alternation of them, so each can
 * take part in a fold to several characters. This is so for /ii when perl was
 * started with PERL_FOLD_II=1. Otherwise a class matches one whole character. */
#define CLASS_IS_ALTERNATION                                                \
    (RExC_i_is_simple && FOLD && ! FOLD_SIMPLE && ! LOC && ! UNLIKELY(IN_BYTES))

/* The sequences in a (?[ ]) then have their full folds. Its characters are
 * still tested whole. The set is read under /u even where /l is in force. */
#define SET_SEQUENCES_FOLD_FULL  (CLASS_IS_ALTERNATION && ! RExC_set_in_locale)

/* In a (*fold_classes:...) the operands of a (?[ ]) are sets of words. */
#define SET_HAS_WORDS            (SET_SEQUENCES_FOLD_FULL && RExC_in_fold_classes)

/* For programs that want to be strictly Unicode compatible by dying if any
 * attempt is made to match a non-Unicode code point against a Unicode
 * property.  */
#define ALWAYS_WARN_SUPER  ckDEAD(packWARN(WARN_NON_UNICODE))

#define OOB_NAMEDCLASS          -1

/* There is no code point that is out-of-bounds, so this is problematic.  But
 * its only current use is to initialize a variable that is always set before
 * looked at. */
#define OOB_UNICODE             0xDEADBEEF

#define CHR_SVLEN(sv) (UTF ? sv_len_utf8(sv) : SvCUR(sv))


/* length of regex to show in messages that don't mark a position within */
#define RegexLengthToShowInErrorMessages 127

/* Lower len, the number of bytes of s to show, to the start of the character
 * that it falls in. There must be a byte at s[len]. */
#define TRIM_TO_CHARACTER(utf8, s, len) STMT_START {                    \
    if (utf8) {                                                         \
        while ((len) > 0 && UTF8_IS_CONTINUATION(((const U8 *)(s))[len])) \
            (len)--;                                                    \
    }                                                                   \
} STMT_END

/*
 * If MARKER[12] are adjusted, be sure to adjust the constants at the top
 * of t/op/regmesg.t, the tests in t/op/re_tests, and those in
 * op/pragma/warn/regcomp.
 */
#define MARKER1 "<-- HERE"    /* marker as it appears in the description */
#define MARKER2 " <-- HERE "  /* marker as it appears within the regex */

#define REPORT_LOCATION " in regex; marked by " MARKER1    \
                        " in m/%" UTF8f MARKER2 "%" UTF8f "/"

/* The code in this file in places uses one level of recursion with parsing
 * rebased to an alternate string constructed by us in memory.  This can take
 * the form of something that is completely different from the input, or
 * something that uses the input as part of the alternate.  In the first case,
 * there should be no possibility of an error, as we are in complete control of
 * the alternate string.  But in the second case we don't completely control
 * the input portion, so there may be errors in that.  Here's an example:
 *      /[abc\x{DF}def]/ui
 * is handled specially because \x{df} folds to a sequence of more than one
 * character: 'ss'.  What is done is to create and parse an alternate string,
 * which looks like this:
 *      /(?:\x{DF}|[abc\x{DF}def])/ui
 * where it uses the input unchanged in the middle of something it constructs,
 * which is a branch for the DF outside the character class, and clustering
 * parens around the whole thing. (It knows enough to skip the DF inside the
 * class while in this substitute parse.) 'abc' and 'def' may have errors that
 * need to be reported.  The general situation looks like this:
 *
 *                                       |<------- identical ------>|
 *              sI                       tI               xI       eI
 * Input:       ---------------------------------------------------------------
 * Constructed:         ---------------------------------------------------
 *                      sC               tC               xC       eC     EC
 *                                       |<------- identical ------>|
 *
 * sI..eI   is the portion of the input pattern we are concerned with here.
 * sC..EC   is the constructed substitute parse string.
 *  sC..tC  is constructed by us
 *  tC..eC  is an exact duplicate of the portion of the input pattern tI..eI.
 *          In the diagram, these are vertically aligned.
 *  eC..EC  is also constructed by us.
 * xC       is the position in the substitute parse string where we found a
 *          problem.
 * xI       is the position in the original pattern corresponding to xC.
 *
 * We want to display a message showing the real input string.  Thus we need to
 * translate from xC to xI.  We know that xC >= tC, since the portion of the
 * string sC..tC has been constructed by us, and so shouldn't have errors.  We
 * get:
 *      xI = tI + (xC - tC)
 *
 * When the substitute parse is constructed, the code needs to set:
 *      RExC_start (sC)
 *      RExC_end (eC)
 *      RExC_copy_start_in_input  (tI)
 *      RExC_copy_start_in_constructed (tC)
 * and restore them when done.
 *
 * During normal processing of the input pattern, both
 * 'RExC_copy_start_in_input' and 'RExC_copy_start_in_constructed' are set to
 * sI, so that xC equals xI.
 */

#define sI              RExC_precomp
#define eI              RExC_precomp_end
#define sC              RExC_start
#define eC              RExC_end
#define tI              RExC_copy_start_in_input
#define tC              RExC_copy_start_in_constructed
#define xI(xC)          (tI + (xC - tC))
#define xI_offset(xC)   (xI(xC) - sI)

#define REPORT_LOCATION_ARGS(xC)                                            \
    UTF8fARG(UTF,                                                           \
             (xI(xC) > eI) /* Don't run off end */                          \
              ? eI - sI   /* Length before the <--HERE */                   \
              : ((xI_offset(xC) >= 0)                                       \
                 ? xI_offset(xC)                                            \
                 : (croak("panic: %s: %d: negative offset: "                \
                                    " %td trying to output message for "    \
                                    " pattern %.*s",                        \
                                    __FILE__, __LINE__, xI_offset(xC),      \
                                    ((int) (eC - sC)), sC), 0)),            \
             sI),         /* The input pattern printed up to the <--HERE */ \
    UTF8fARG(UTF,                                                           \
             (xI(xC) > eI) ? 0 : eI - xI(xC), /* Length after <--HERE */    \
             (xI(xC) > eI) ? eI : xI(xC))     /* pattern after <--HERE */

/* Used to point after bad bytes for an error message, but avoid skipping
 * past a nul byte. */
#define SKIP_IF_CHAR(s, e) (!*(s) ? 0 : UTF ? UTF8_SAFE_SKIP(s, e) : 1)

/*
 * Calls SAVEDESTRUCTOR_X if needed, then calls Perl_croak with the given
 * arg. Show regex, up to a maximum length. If it's too long, chop and add
 * "...".
 */
#define FAIL_(code) STMT_START {                                        \
    const char *ellipses = "";                                          \
    IV len = RExC_precomp_end - RExC_precomp;                           \
                                                                        \
    if (len > RegexLengthToShowInErrorMessages) {                       \
        /* chop 10 shorter than the max, to ensure meaning of "..." */  \
        len = RegexLengthToShowInErrorMessages - 10;                    \
        TRIM_TO_CHARACTER(UTF, RExC_precomp, len);                      \
        ellipses = "...";                                               \
    }                                                                   \
    code;                                                               \
} STMT_END

#define FAIL(msg) FAIL_(                            \
    croak("%s in regex m/%" UTF8f "%s/",         \
            msg, UTF8fARG(UTF, len, RExC_precomp), ellipses))

#define FAIL2(msg,arg) FAIL_(                       \
    croak(msg " in regex m/%" UTF8f "%s/",       \
            arg, UTF8fARG(UTF, len, RExC_precomp), ellipses))

#define FAIL3(msg,arg1,arg2) FAIL_(                         \
    croak(msg " in regex m/%" UTF8f "%s/",                  \
     arg1, arg2, UTF8fARG(UTF, len, RExC_precomp), ellipses))

/*
 * Simple_vFAIL -- like FAIL, but marks the current location in the scan
 */
#define Simple_vFAIL(m) STMT_START {                                    \
    croak("%s" REPORT_LOCATION,                                         \
            m, REPORT_LOCATION_ARGS(RExC_parse));                       \
} STMT_END

#define vFAIL(m) Simple_vFAIL(m)

/*
 * Like Simple_vFAIL(), but accepts extra arguments.
 */
#define Simple_vFAILn(m, ...) STMT_START {                              \
    S_re_croak(aTHX_ UTF, m REPORT_LOCATION, __VA_ARGS__,               \
                      REPORT_LOCATION_ARGS(RExC_parse));                \
} STMT_END

#define vFAIL2(m,a1) Simple_vFAILn(m, a1)

#define vFAIL3(m,a1,a2) Simple_vFAILn(m, a1, a2)

#define vFAIL4(m,a1,a2,a3) Simple_vFAILn(m, a1, a2, a3)

/* Under 'use bytes' a pattern is octets, so code point 'cp' above 0xFF
 * cannot be a single character of it, as in a bracketed class */
#define vFAIL_WIDE_UNDER_BYTES(cp)                                      \
    vFAIL2("Use of code point 0x%" UVXf " out of range under \"use bytes\"", \
           (UV) (cp))

/* A specialized version of vFAIL2 that works with UTF8f */
#define vFAIL2utf8f(m, a1) STMT_START {             \
    S_re_croak(aTHX_ UTF, m REPORT_LOCATION, a1,  \
            REPORT_LOCATION_ARGS(RExC_parse));      \
} STMT_END

#define vFAIL3utf8f(m, a1, a2) STMT_START {             \
    S_re_croak(aTHX_ UTF, m REPORT_LOCATION, a1, a2,  \
            REPORT_LOCATION_ARGS(RExC_parse));          \
} STMT_END

/* Setting this to NULL is a signal to not output warnings */
#define TURN_OFF_WARNINGS_IN_SUBSTITUTE_PARSE                               \
    STMT_START {                                                            \
      RExC_save_copy_start_in_constructed  = RExC_copy_start_in_constructed;\
      RExC_copy_start_in_constructed = NULL;                                \
    } STMT_END
#define RESTORE_WARNINGS                                                    \
    RExC_copy_start_in_constructed = RExC_save_copy_start_in_constructed

/* Since a warning can be generated multiple times as the input is reparsed, we
 * output it the first time we come to that point in the parse, but suppress it
 * otherwise. The temporary qr// that compiles the code blocks leaves all
 * pattern warnings to the original. A NULL RExC_copy_start_in_constructed
 * also suppresses warnings */
#define TO_OUTPUT_WARNINGS(loc)                                         \
                    TO_OUTPUT_WARNINGS_AFTER_(loc, RExC_latest_warn_offset)
#define TO_OUTPUT_POSIX_WARNINGS(loc)                                   \
              TO_OUTPUT_WARNINGS_AFTER_(loc, RExC_latest_posix_warn_offset)
#define TO_OUTPUT_WARNINGS_AFTER_(loc, offset)                          \
  (   RExC_copy_start_in_constructed                                    \
   && !(RExC_pm_flags & PMf_REPARSING)                                  \
   && ((xI(loc)) - RExC_precomp) > (ptrdiff_t) (offset))

/* After we've emitted a warning, we save the position in the input so we don't
 * output it again */
#define UPDATE_WARNINGS_LOC(loc)                                        \
    STMT_START {                                                        \
        if (TO_OUTPUT_WARNINGS(loc)) {                                  \
            RExC_latest_warn_offset = WARNINGS_OFFSET_(loc);            \
        }                                                               \
    } STMT_END
#define UPDATE_POSIX_WARNINGS_LOC(loc)                                  \
    STMT_START {                                                        \
        if (TO_OUTPUT_POSIX_WARNINGS(loc)) {                            \
            RExC_latest_posix_warn_offset = WARNINGS_OFFSET_(loc);      \
        }                                                               \
        UPDATE_WARNINGS_LOC(loc);                                       \
    } STMT_END
#define WARNINGS_OFFSET_(loc) (MAX(sI, MIN(eI, xI(loc))) - RExC_precomp)

/* 'warns' is the output of the packWARNx macro used in 'code' */
#define WARN_HELPER_(loc, warns, code)                                  \
    STMT_START {                                                        \
        if (! RExC_copy_start_in_constructed) {                         \
            croak("panic! %s: %d: Tried to warn when none"              \
                              " expected at '%s'",                      \
                              __FILE__, __LINE__, loc);                 \
        }                                                               \
        if (TO_OUTPUT_WARNINGS(loc)) {                                  \
            code;                                                       \
            UPDATE_WARNINGS_LOC(loc);                                   \
        }                                                               \
    } STMT_END

/* m is not necessarily a "literal string", in this macro */
#define warn_non_literal_string(loc, packed_warn, m)                    \
    WARN_HELPER_(loc, packed_warn,                                      \
                      Perl_warner(aTHX_ packed_warn,                    \
                                       "%s" REPORT_LOCATION,            \
                                  m, REPORT_LOCATION_ARGS(loc)))
#define reg_warn_non_literal_string(loc, m)                             \
                warn_non_literal_string(loc, packWARN(WARN_REGEXP), m)

#define ckWARN2_non_literal_string(loc, packwarn, m, a1)                    \
    STMT_START {                                                            \
                char * format;                                              \
                Size_t format_size = strlen(m) + strlen(REPORT_LOCATION)+ 1;\
                Newx(format, format_size, char);                            \
                my_strlcpy(format, m, format_size);                         \
                my_strlcat(format, REPORT_LOCATION, format_size);           \
                SAVEFREEPV(format);                                         \
                WARN_HELPER_(loc, packwarn,                                 \
                      Perl_ck_warner(aTHX_ packwarn,                        \
                                        format,                             \
                                        a1, REPORT_LOCATION_ARGS(loc)));    \
    } STMT_END

#define ckWARNreg(loc,m)                                                \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                            \
                      Perl_ck_warner(aTHX_ packWARN(WARN_REGEXP),       \
                                          m REPORT_LOCATION,            \
                                          REPORT_LOCATION_ARGS(loc)))

/* For what is a warning, but an error when 'refuse' is true, as it is for some
 * under 'use re "strict"'.  The error doesn't need the warning to be enabled.
 * The second form is for a message with arguments. */
#define ckWARNreg_or_fail(loc, refuse, m)                               \
    STMT_START {                                                        \
        if (refuse) {                                                   \
            croak("%s" REPORT_LOCATION, m, REPORT_LOCATION_ARGS(loc));  \
        }                                                               \
        ckWARNreg(loc, m);                                              \
    } STMT_END

/* What "use re 'lint'" refuses and "use re 'strict'" does not.  The error is
 * only remembered here, and given when the whole pattern is compiled, so that
 * one that 'strict' has for the same pattern comes first.  The first of these
 * is the one that is given. */
#define FAIL_lintn(loc, m, ...)                                         \
    STMT_START {                                                        \
        S_refuse_when_done(aTHX_ pRExC_state, m REPORT_LOCATION,        \
                                 __VA_ARGS__, REPORT_LOCATION_ARGS(loc)); \
        UPDATE_WARNINGS_LOC(loc);   /* It is not warned of as well */   \
    } STMT_END
#define FAIL_lint(loc, m)   FAIL_lintn(loc, "%s", m)

/* Like the two above for what is a warning if it is not refused.  'refuse' is
 * true only under 'lint'. */
#define ckWARNreg_lint(loc, refuse, m)                                  \
    STMT_START {                                                        \
        if (refuse) {                                                   \
            FAIL_lint(loc, m);                                          \
        }                                                               \
        else {                                                          \
            ckWARNreg(loc, m);                                          \
        }                                                               \
    } STMT_END

#define ckWARNreg_lintn(loc, refuse, m, ...)                            \
    STMT_START {                                                        \
        if (refuse) {                                                   \
            FAIL_lintn(loc, m, __VA_ARGS__);                            \
        }                                                               \
        else {                                                          \
            ckWARNreg_or_failn(loc, false, m, __VA_ARGS__);             \
        }                                                               \
    } STMT_END

#define ckWARNreg_or_failn(loc, refuse, m, ...)                         \
    STMT_START {                                                        \
        if (refuse) {                                                   \
            S_re_croak(aTHX_ UTF, m REPORT_LOCATION, __VA_ARGS__,       \
                              REPORT_LOCATION_ARGS(loc));               \
        }                                                               \
        WARN_HELPER_(loc, packWARN(WARN_REGEXP),                        \
                      Perl_ck_warner(aTHX_ packWARN(WARN_REGEXP),       \
                                          m REPORT_LOCATION,            \
                                          __VA_ARGS__,                  \
                                          REPORT_LOCATION_ARGS(loc)));  \
    } STMT_END

/* The same for a deprecation warning */
#define ckWARNdep_lint(loc, refuse, category, m)                        \
    STMT_START {                                                        \
        if (refuse) {                                                   \
            FAIL_lint(loc, m);                                          \
        }                                                               \
        else {                                                          \
            ckWARNdep(loc, category, m);                                \
        }                                                               \
    } STMT_END

/* The same for the message that a function gave which reads an escape.  It has
 * no category if it is an error under 'lint'. */
#define warn_escape_or_lint(loc, packed_warn, m)                        \
    STMT_START {                                                        \
        if (! packed_warn) {                                            \
            FAIL_lint(loc, m);                                          \
        }                                                               \
        else if (TO_OUTPUT_WARNINGS(loc)) {                             \
            warn_non_literal_string(loc, packed_warn, m);               \
        }                                                               \
    } STMT_END

#define vWARN(loc, m)                                                   \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                            \
                      Perl_warner(aTHX_ packWARN(WARN_REGEXP),          \
                                       m REPORT_LOCATION,               \
                                       REPORT_LOCATION_ARGS(loc)))      \

#define vWARN_dep(loc,category,m)                                           \
    WARN_HELPER_(loc, packWARN(category),                                   \
                      Perl_warner(aTHX_ packWARN(category),                 \
                                       m REPORT_LOCATION,                   \
                                       REPORT_LOCATION_ARGS(loc)))

#define ckWARNdep(loc,category,m)                                           \
    WARN_HELPER_(loc, packWARN(category),                                   \
                      Perl_ck_warner_d(aTHX_ packWARN(category),            \
                                            m REPORT_LOCATION,              \
                                            REPORT_LOCATION_ARGS(loc)))

#define ckWARNregdep(loc,category,m)                                        \
    WARN_HELPER_(loc, packWARN2(category, WARN_REGEXP),                     \
                      Perl_ck_warner_d(aTHX_ packWARN2(category,            \
                                                      WARN_REGEXP),         \
                                             m REPORT_LOCATION,             \
                                             REPORT_LOCATION_ARGS(loc)))

#define ckWARN2reg_d(loc,m, a1)                                             \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                                \
                      Perl_ck_warner_d(aTHX_ packWARN(WARN_REGEXP),         \
                                            m REPORT_LOCATION,              \
                                            a1, REPORT_LOCATION_ARGS(loc)))

#define ckWARN2reg(loc, m, a1)                                              \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                                \
                      Perl_ck_warner(aTHX_ packWARN(WARN_REGEXP),           \
                                          m REPORT_LOCATION,                \
                                          a1, REPORT_LOCATION_ARGS(loc)))

#define vWARN3(loc, m, a1, a2)                                              \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                                \
                      Perl_warner(aTHX_ packWARN(WARN_REGEXP),              \
                                       m REPORT_LOCATION,                   \
                                       a1, a2, REPORT_LOCATION_ARGS(loc)))

#define ckWARN3reg(loc, m, a1, a2)                                          \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                                \
                      Perl_ck_warner(aTHX_ packWARN(WARN_REGEXP),           \
                                          m REPORT_LOCATION,                \
                                          a1, a2,                           \
                                          REPORT_LOCATION_ARGS(loc)))

#define vWARN4(loc, m, a1, a2, a3)                                      \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                            \
                      Perl_warner(aTHX_ packWARN(WARN_REGEXP),          \
                                       m REPORT_LOCATION,               \
                                       a1, a2, a3,                      \
                                       REPORT_LOCATION_ARGS(loc)))

#define ckWARN4reg(loc, m, a1, a2, a3)                                  \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                            \
                      Perl_ck_warner(aTHX_ packWARN(WARN_REGEXP),       \
                                          m REPORT_LOCATION,            \
                                          a1, a2, a3,                   \
                                          REPORT_LOCATION_ARGS(loc)))

#define vWARN5(loc, m, a1, a2, a3, a4)                                  \
    WARN_HELPER_(loc, packWARN(WARN_REGEXP),                            \
                      Perl_warner(aTHX_ packWARN(WARN_REGEXP),          \
                                       m REPORT_LOCATION,               \
                                       a1, a2, a3, a4,                  \
                                       REPORT_LOCATION_ARGS(loc)))

#define ckWARNexperimental(loc, class, m)                               \
    STMT_START {                                                        \
        if (! RExC_warned_ ## class) { /* warn once per compilation */  \
            RExC_warned_ ## class = 1;                                  \
            WARN_HELPER_(loc, packWARN(class),                          \
                      Perl_ck_warner_d(aTHX_ packWARN(class),           \
                                            m REPORT_LOCATION,          \
                                            REPORT_LOCATION_ARGS(loc)));\
        }                                                               \
    } STMT_END

#define ckWARNexperimental_with_arg(loc, class, m, arg)                 \
    STMT_START {                                                        \
        if (! RExC_warned_ ## class) { /* warn once per compilation */  \
            RExC_warned_ ## class = 1;                                  \
            WARN_HELPER_(loc, packWARN(class),                          \
                      Perl_ck_warner_d(aTHX_ packWARN(class),           \
                                       m REPORT_LOCATION,               \
                                       arg, REPORT_LOCATION_ARGS(loc)));\
        }                                                               \
    } STMT_END

/* Convert between a pointer to a node and its offset from the beginning of the
 * program */
#define REGNODE_p(offset)    (RExC_emit_start + (offset))
#define REGNODE_OFFSET(node) (assert((node) >= RExC_emit_start),        \
                              (SSize_t) ((node) - RExC_emit_start))

#define ProgLen(ri) ri->proglen
#define SetProgLen(ri,x) ri->proglen = x

#if PERL_ENABLE_EXPERIMENTAL_REGEX_OPTIMISATIONS
#define EXPERIMENTAL_INPLACESCAN
#endif /*PERL_ENABLE_EXPERIMENTAL_REGEX_OPTIMISATIONS*/

#define DEBUG_RExC_seen()                                                   \
        DEBUG_OPTIMISE_MORE_r({                                             \
            Perl_re_printf( aTHX_ "RExC_seen: ");                           \
                                                                            \
            if (RExC_seen & REG_ZERO_LEN_SEEN)                              \
                Perl_re_printf( aTHX_ "REG_ZERO_LEN_SEEN ");                \
                                                                            \
            if (RExC_seen & REG_LOOKBEHIND_SEEN)                            \
                Perl_re_printf( aTHX_ "REG_LOOKBEHIND_SEEN ");              \
                                                                            \
            if (RExC_seen & REG_GPOS_SEEN)                                  \
                Perl_re_printf( aTHX_ "REG_GPOS_SEEN ");                    \
                                                                            \
            if (RExC_seen & REG_SCRIPT_RUN_SEEN)                            \
                Perl_re_printf( aTHX_ "REG_SCRIPT_RUN_SEEN ");              \
                                                                            \
            if (RExC_seen & REG_RECURSE_SEEN)                               \
                Perl_re_printf( aTHX_ "REG_RECURSE_SEEN ");                 \
                                                                            \
            if (RExC_seen & REG_TOP_LEVEL_BRANCHES_SEEN)                    \
                Perl_re_printf( aTHX_ "REG_TOP_LEVEL_BRANCHES_SEEN ");      \
                                                                            \
            if (RExC_seen & REG_VERBARG_SEEN)                               \
                Perl_re_printf( aTHX_ "REG_VERBARG_SEEN ");                 \
                                                                            \
            if (RExC_seen & REG_CUTGROUP_SEEN)                              \
                Perl_re_printf( aTHX_ "REG_CUTGROUP_SEEN ");                \
                                                                            \
            if (RExC_seen & REG_RUN_ON_COMMENT_SEEN)                        \
                Perl_re_printf( aTHX_ "REG_RUN_ON_COMMENT_SEEN ");          \
                                                                            \
            if (RExC_seen & REG_UNFOLDED_MULTI_SEEN)                        \
                Perl_re_printf( aTHX_ "REG_UNFOLDED_MULTI_SEEN ");          \
                                                                            \
            if (RExC_seen & REG_LOOKAROUND_CALL_SEEN)                       \
                Perl_re_printf( aTHX_ "REG_LOOKAROUND_CALL_SEEN ");         \
                                                                            \
            if (RExC_seen & REG_UNBOUNDED_QUANTIFIER_SEEN)                  \
                Perl_re_printf( aTHX_ "REG_UNBOUNDED_QUANTIFIER_SEEN ");    \
                                                                            \
            if (RExC_seen & REG_PESSIMIZE_SEEN)                             \
                Perl_re_printf( aTHX_ "REG_PESSIMIZE_SEEN ");               \
                                                                            \
            if (RExC_seen & REG_OPFAIL_SEEN)                                \
                Perl_re_printf( aTHX_ "REG_OPFAIL_SEEN ");                  \
                                                                            \
            Perl_re_printf( aTHX_ "\n");                                    \
        });

#define DEBUG_SHOW_STUDY_FLAG(flags,flag) \
  if ((flags) & flag) Perl_re_printf( aTHX_  "%s ", #flag)


#ifdef DEBUGGING
#  define DEBUG_STUDYDATA(where, data, depth, is_inf, min, stopmin, delta) \
                    debug_studydata(where, data, depth, is_inf, min, stopmin, delta)

#  define DEBUG_PEEP(str, scan, depth, flags)   \
                    debug_peep(str, pRExC_state, scan, depth, flags)
#else
#  define DEBUG_STUDYDATA(where, data, depth, is_inf, min, stopmin, delta) NOOP
#  define DEBUG_PEEP(str, scan, depth, flags)         NOOP
#endif

#define REGTAIL(x,y,z) regtail((x),(y),(z),depth+1)
#ifdef DEBUGGING
#define REGTAIL_STUDY(x,y,z) regtail_study((x),(y),(z),depth+1)
#else
#define REGTAIL_STUDY(x,y,z) regtail((x),(y),(z),depth+1)
#endif

#define MADE_TRIE       1
#define MADE_JUMP_TRIE  2
#define MADE_EXACT_TRIE 4

/* Fold a character of a pattern that is being compiled. This is
 * to_uni_fold_flags_() without its warning that a surrogate or a code point
 * above Unicode has no fold. They fold to themselves, and the program that has
 * the pattern did not ask for the fold. */
PERL_STATIC_INLINE UV
S_fold_for_compiling(pTHX_ const UV cp, U8 *folded, STRLEN *len, const U8 flags)
{
    assert(!(flags & FOLD_FLAGS_LOCALE));

    if (UNLIKELY(isUNICODE_POSSIBLY_PROBLEMATIC(cp))
        && (UNICODE_IS_SURROGATE(cp) || UNICODE_IS_SUPER(cp)))
    {
        *len = uv_to_utf8(folded, cp) - folded;
        return cp;
    }
    return to_uni_fold_flags_(cp, folded, len, flags);
}

#define fold_for_compiling(cp, folded, len, flags) \
    S_fold_for_compiling(aTHX_ cp, folded, len, flags)

/* Find the shortest input that can fold to this UTF-8 string.  Overlapping
 * folds require considering every possible ending, rather than consuming the
 * first fold found.  Unicode folds expand to at most three characters, so a
 * rolling window holds all the prefix lengths needed by the next step. */
PERL_STATIC_INLINE STRLEN
S_minimum_folded_chars(const U8 *s, const U8 *end, bool ascii_restricted)
{
    const U8 *starts[UTF8_MAX_FOLD_CHAR_EXPAND + 1];
    STRLEN costs[UTF8_MAX_FOLD_CHAR_EXPAND + 1] = { 0 };
    STRLEN chars = 0;

    while (s < end) {
        const U8 *next = s + UTF8SKIP(s);
        STRLEN best = costs[chars % C_ARRAY_LENGTH(costs)] + 1;

        starts[chars % C_ARRAY_LENGTH(starts)] = s;
        chars++;

        for (STRLEN span = 2;
             span <= UTF8_MAX_FOLD_CHAR_EXPAND && span <= chars;
             span++)
        {
            const U8 *first = starts[(chars - span) % C_ARRAY_LENGTH(starts)];

            if (ascii_restricted) {
                const U8 *p = first;
                while (p < next && !isASCII(*p))
                    p += UTF8SKIP(p);
                if (p < next)
                    continue;
            }

            if (is_MULTI_CHAR_FOLD_utf8_safe(first, next)
                    == (STRLEN)(next - first))
            {
                const STRLEN folded_cost =
                    costs[(chars - span) % C_ARRAY_LENGTH(costs)] + 1;
                best = MIN(best, folded_cost);
            }
        }

        costs[chars % C_ARRAY_LENGTH(costs)] = best;
        s = next;
    }

    return costs[chars % C_ARRAY_LENGTH(costs)];
}

/* Locale folding can turn dotted capital I into a plain i at match time,
 * letting fi and ffi match ligatures. The caller has room for a full fold
 * in folded. */
PERL_STATIC_INLINE STRLEN
S_minimum_turkic_folded_chars(pTHX_ const U8 *s, const U8 *end, U8 *folded)
{
    U8 *out = folded;
    while (s < end) {
        STRLEN len;
        UV value = valid_utf8_to_uv(s, &len);
        s += len;
        if (value == LATIN_CAPITAL_LETTER_I_WITH_DOT_ABOVE)
            value = 'i';
        else if (value == 'I')
            value = LATIN_SMALL_LETTER_DOTLESS_I;
        fold_for_compiling(value, out, &len, FOLD_FLAGS_FULL);
        out += len;
    }
    return S_minimum_folded_chars(folded, out, false);
}

/* These two functions currently do the exact same thing */
#define ssc_init_zero           ssc_init

#define ssc_add_cp(ssc, cp)   ssc_add_range((ssc), (cp), (cp))
#define ssc_match_all_cp(ssc) ssc_add_range(ssc, 0, UV_MAX)

#ifdef DEBUGGING
#define REGNODE_GUTS(state,op,extra_size) \
    regnode_guts_debug(state,op,extra_size)
#else
#define REGNODE_GUTS(state,op,extra_size) \
    regnode_guts(state,extra_size)
#endif

#define CLEAR_OPTSTART                                                          \
    if (optstart) STMT_START {                                                  \
        DEBUG_OPTIMISE_r(Perl_re_printf( aTHX_                                  \
                              " (%" IVdf " nodes)\n", (IV)(node - optstart)));  \
        optstart=NULL;                                                          \
    } STMT_END

#define DUMPUNTIL(b,e)                                          \
    CLEAR_OPTSTART;                                             \
    node = dumpuntil(r,start,(b),(e),last,sv,indent+1,depth+1);

#define REGNODE_STEP_OVER(ret,t1,t2) \
    NEXT_OFF_set(REGNODE_p(ret), ((sizeof(t1)+sizeof(t2))/sizeof(regnode)));

/* The kind of trie that text under simple folding can be a word of, or 0 */
PERL_STATIC_INLINE U8
S_simple_fold_trie_type(const regex_charset charset, const char * const text,
                        const STRLEN len, const bool is_utf8)
{
    switch (charset) {
      case REGEX_LOCALE_CHARSET:    /* The folds are not known until run time */
        return 0;

      case REGEX_ASCII_MORE_RESTRICTED_CHARSET:
        return TRIE_EXACTFS_AA;

      case REGEX_DEPENDS_CHARSET:
        /* What a native character above ASCII matches depends on the string */
        return is_utf8 || is_utf8_invariant_string((const U8 *) text, len)
               ? EXACTFS
               : 0;

      default:
        return EXACTFS;
    }
}

/* The kind of trie that the text in 'node' can be a word of, or 0 */
PERL_STATIC_INLINE U8
S_trie_node_type(const regnode * const node, const bool is_utf8)
{
    if (OP(node) == EXACTFS) {
        return S_simple_fold_trie_type(EXACTFS_CHARSET(node), STRING(node),
                                       STR_LEN(node), is_utf8);
    }

    return TRIE_TYPE(OP(node));
}

#endif /* #if defined(PERL_CORE) || defined(PERL_EXT_RE_BUILD) */

#endif /* PERL_REGCOMP_INTERNAL_H */
