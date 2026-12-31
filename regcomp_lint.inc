/* What "use re 'lint'" has against the structure of a pattern.
 *
 * Some slips can be seen only in how the parts of a pattern stand to each
 * other: a lazy quantifier with nothing behind it, or an alternative that is
 * there twice.  The compiler does not keep the pattern in a form that shows
 * this, so under 'lint' it notes the parts as it reads them.  When all of the
 * pattern is read, and nothing else is wrong with it, check_outline() looks at
 * them.
 *
 * The parts are in an array in the order in which they begin, each with the
 * place behind its last descendant.  A group has its alternatives as children,
 * and an alternative the parts that follow one another in it.  A conditional
 * that tests a lookaround has that as its first child.
 *
 * Nothing is noted while the compiler reads text that it made itself, and what
 * it reads anew after a restart is noted anew. */

enum lint_kind {
    LINT_ARM,           /* An alternative */

    /* These have no parts */
    LINT_TEXT,          /* Characters, or anything else that takes some */
    LINT_NOTHING,       /* \N{PERL_EMPTY_STRING} */
    LINT_START,         /* \A, or ^ without /m */
    LINT_LINE_START,    /* ^ with /m */
    LINT_END,           /* \z */
    LINT_LAST_LINE,     /* \Z, or $ without /m */
    LINT_LINE_END,      /* $ with /m */
    LINT_TEST,          /* \b, \B, \G and (*fold_break) */
    LINT_KEEP,          /* \K */
    LINT_FAIL,          /* (*FAIL) without an argument */
    LINT_REF,           /* A reference to a capture group */
    LINT_EFFECT,        /* A (*MARK) or a code block, which takes nothing */
    LINT_CUT,           /* Another verb, with which the match or the attempt can
                           end */
    LINT_ACCEPT,        /* (*ACCEPT), which ends the match, or only the innermost
                           atomic group, call or so that it is in */
    LINT_CALL,          /* A call of a group or of the whole pattern */

    /* These can have some */
    LINT_DYNAMIC,       /* (??{...}), or a conditional with code.  Most is not
                           asked of a pattern with one of these or of the last
                           four */
    LINT_GROUP,         /* Also the pattern as a whole */
    LINT_RESET,         /* (?|...) */
    LINT_CAPTURE,
    LINT_ATOMIC,
    LINT_RUN,           /* A script run */
    LINT_LOOK,          /* A lookaround */
    LINT_IF,            /* (?(1)...) and (?(<name>)...) */
    LINT_IF_LOOK,       /* (?(?=...)...) */
    LINT_IF_CALLED,     /* (?(R)...) */
    LINT_DEFINE
};

/* What the first way is in which a part can match at a position */
enum lint_first {
    LINT_UNKNOWN,       /* Always a safe answer */
    LINT_EMPTY_IF_ANY,  /* If there is one, it takes nothing */
    LINT_ALWAYS_EMPTY   /* There is one at every position, and takes nothing */
};

/* The least that has to be taken to get past a part, on the way to a verb in it
 * that can end the match or the attempt, and on the way to an (*ACCEPT).  This is
 * in thirds of a character, as below, and no more than LINT_ENOUGH, which is more
 * than a character. */
struct lint_width {
    U8 pass;
    U8 stop;
    U8 accept;
};

struct lint_part {
    U32 parent;
    U32 after;          /* The next part that is not inside this one */
    U32 start;          /* Where the text begins, as an offset */
    U32 end;            /* Of an alternative, where it ends.  Of any other part
                           where a message about it points */
    U32 anchor;         /* Where one points to before the quantifier */
    U32 body;           /* Of a group, where its next alternative begins */
    U32 number;         /* Of a capture, or that a reference or call is to */
    U32 name;           /* Instead of a number, where the name is */
    U32 name_length;
    U32 taken;          /* The least that a text takes each time */
    U32 sequence_takes; /* The same for the sequences in a class, or 0 */
    U32 captures;       /* How many capture groups it is or has in it */
    U32 flags;          /* Of an alternative, the modifiers it begins with */
    I32 min, max;       /* Of the quantifier */

    /* Filled in once the whole pattern is read.  Lengths are in thirds of a
     * character, as a character can match three that it folds to.  So a letter
     * that is in such a fold counts for one third, and any other character for
     * three. */
    U32 least;          /* The least that it takes */
    U32 target;         /* The part that a call is to */
    struct lint_width left;     /* Read from its end to the left */
    struct lint_width right;    /* Read from its start to the right */
    struct lint_width rest;     /* Of what is behind it in its alternative */
    U8 before;          /* The least that is taken before it, and behind it, as
                           an anchor there sees it.  In an alternative the first
                           is of the part that is looked at next */
    U8 behind;
    U8 call_takes;      /* The least that a call of this group takes */
    U8 arms;            /* How many alternatives it has, up to 2 */
    U8 kind;
    U8 charset;
    U8 suffix;          /* '?', '+' or 0 */
    U8 sequences;       /* How many sequences of characters a class has, and
                           \P{}s that exclude some, up to 2.  For a (?[ ]) with
                           any sequence this counts what else is in it as one
                           more. */
    U8 first;
    bool quantified   : 1;
    bool clear        : 1;  /* A round clears the captures of the one before,
                               and a negative condition those of its body */
    bool clear_known  : 1;  /* It is a (*clear_capture_mode:...) or so */
    bool fold_classes : 1;
    bool has_arm      : 1;
    bool zero_width   : 1;  /* Can only match the empty string */
    bool can_be_empty : 1;
    bool body_empty   : 1;  /* The same without the quantifier */
    bool calm         : 1;  /* There is nothing dynamic in it */
    bool offers_text  : 1;  /* Some way takes text */
    bool vanishes     : 1;  /* As if it was not there, like (?:) */
    bool idle         : 1;  /* The quantifier makes nothing but an empty match
                               optional */
    bool folds_across : 1;  /* One character can match several of the text */
    bool strict       : 1;  /* That is under /aa */
    bool has_single   : 1;  /* A class with more than sequences in it */
    bool has_sequence : 1;  /* A class with a sequence in it */
    bool has_complement : 1;    /* A class with a \P{} in it that excludes
                                   sequences, so it matches one character */
    bool is_open      : 1;  /* A class that has more than what is written in it,
                               such as \w, [^a] or \p{L} */
    bool is_computed  : 1;  /* A (?[ ]) with an operator other than '+' */
    bool is_called    : 1;
    bool is_negative  : 1;  /* A lookaround that has to fail */
    bool folds        : 1;  /* Something in a class is written under /i */
    bool is_atomic    : 1;  /* A script run that is not tried in another way */

    /* If each way begins with a ^ or \A, or some way does, and the same for a
     * $, \z or \Z at the end */
    bool all_open     : 1;
    bool some_open    : 1;
    bool all_close    : 1;
    bool some_close   : 1;

    /* Of where it stands.  For an alternative this is of the part in it that
     * is looked at next. */
    bool is_last      : 1;  /* Nothing is behind it, nor can it be entered
                               again */
    bool after_empty  : 1;  /* All before it can be empty */
    bool elsewhere    : 1;  /* It is matched where it is called from */
};

/* Text that is no part of the pattern: a comment, or white space under /x */
struct lint_gap {
    U32 start;
    U32 end;
};

struct lint_outline {
    SV *sv;                 /* Has the parts */
    SV *gaps;               /* An array of lint_gap, in their order and apart
                               from one another, or NULL */
    struct lint_part *parts;
    U32 count;
    U32 current;            /* The innermost part that is being read */
    U8 charset;             /* What the modifiers ask for */
};

#define LINT_NOTES      UNLIKELY(RExC_lint && RExC_copy_start_in_constructed)
#define LINT_PARTS      (pRExC_state->outline->parts)
#define LINT_HAS_PARTS(part)    ((part)->kind == LINT_ARM                   \
                                 || (part)->kind >= LINT_DYNAMIC)
#define LINT_IS_GROUP(part)     inRANGE((part)->kind, LINT_GROUP, LINT_LOOK)
#define LINT_MOST       ((U32) 1 << 30)
#define LINT_ENOUGH     4
#define LINT_IS_CLASS(p)        (*(p) == '['                                \
                                 || (*(p) == '\\' && ((p)[1] == 'p'         \
                                                      || (p)[1] == 'P')))

/* The characters that have to be given of a longer text.  As each takes at least
 * a third, so many take more than one character. */
#define LINT_POINTS     4

/* Begin a part inside the current one */
static struct lint_part *
S_lint_open(pTHX_ RExC_state_t *pRExC_state, enum lint_kind kind)
{
    struct lint_outline * const outline = pRExC_state->outline;
    const STRLEN size = (STRLEN) (outline->count + 1) * sizeof(struct lint_part);

    if (size > SvLEN(outline->sv)) {
        outline->parts = (struct lint_part *) SvGROW(outline->sv, 2 * size);
    }

    struct lint_part * const part = &outline->parts[outline->count];
    Zero(part, 1, struct lint_part);
    part->kind = kind;
    part->parent = outline->current;
    part->charset = outline->charset;
    part->taken = 3;
    outline->current = outline->count++;
    return part;
}

static void
S_lint_begin(pTHX_ RExC_state_t *pRExC_state, const regex_charset charset)
{
    PERL_ARGS_ASSERT_LINT_BEGIN;

    if (! LINT_NOTES) {
        return;
    }

    if (! pRExC_state->outline) {
        SV * const sv = sv_2mortal(newSV(sizeof(struct lint_outline)));
        pRExC_state->outline = (struct lint_outline *) SvPVX(sv);
        pRExC_state->outline->sv = newSV_type_mortal(SVt_PV);
    }
    pRExC_state->outline->gaps = NULL;
    pRExC_state->outline->count = pRExC_state->outline->current = 0;
    pRExC_state->outline->charset = (U8) charset;
    S_lint_open(aTHX_ pRExC_state, LINT_GROUP);
}

/* The compiler passes over the text from 'start' to 'end', which is no part of
 * the pattern.  It can look at the same text more than once, and look ahead. */
static void
S_lint_ignored(pTHX_ RExC_state_t *pRExC_state, const char *start,
               const char *end)
{
    PERL_ARGS_ASSERT_LINT_IGNORED;

    if (! LINT_NOTES || ! pRExC_state->outline || start >= end) {
        return;
    }

    struct lint_outline * const outline = pRExC_state->outline;
    struct lint_gap gap = { (U32) (start - RExC_start),
                            (U32) (end - RExC_start) };
    if (! outline->gaps) {
        outline->gaps = newSVpvs_flags("", SVs_TEMP);
    }

    SV * const sv = outline->gaps;
    const Size_t count = SvCUR(sv) / sizeof(gap);
    sv_catpvn_nomg(sv, (const char *) &gap, sizeof(gap));
    struct lint_gap * const gaps = (struct lint_gap *) SvPVX(sv);

    /* Nearly always it is behind all others */
    Size_t after = count;
    while (after > 0 && gaps[after - 1].start > gap.end) {
        after--;
    }

    /* Join it with those that it touches */
    Size_t first = after;
    while (first > 0 && gaps[first - 1].end >= gap.start) {
        first--;
        gap.start = MIN(gap.start, gaps[first].start);
        gap.end = MAX(gap.end, gaps[first].end);
    }

    Move(gaps + after, gaps + first + 1, count - after, struct lint_gap);
    gaps[first] = gap;
    SvCUR_set(sv, (count - (after - first) + 1) * sizeof(gap));
}

/* An alternative begins at RExC_parse, or before the blanks there */
static void
S_lint_begin_arm(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_BEGIN_ARM;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_part * const arm = S_lint_open(aTHX_ pRExC_state, LINT_ARM);
    arm->start = LINT_PARTS[arm->parent].body;
    arm->flags = RExC_flags & RXf_PMf_STD_PMMOD;
    arm->fold_classes = RExC_in_fold_classes;
}

static void
S_lint_end_arm(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_END_ARM;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_outline * const outline = pRExC_state->outline;
    struct lint_part * const arm = &outline->parts[outline->current];
    assert(arm->kind == LINT_ARM);
    arm->end = (U32) (RExC_parse - RExC_start);
    arm->after = outline->count;
    outline->parts[arm->parent].body = arm->end + 1;
    outline->current = arm->parent;
}

/* Take the text from 'name' on for the name of a group */
static void
S_lint_name(RExC_state_t *pRExC_state, struct lint_part *part, const char *name)
{
    while (isBLANK(*name)) {
        name++;
    }
    const char *end = name;
    while (   end < RExC_end
           && ! isBLANK(*end) && *end != '}' && *end != '>'
           && *end != '\'' && *end != ')')
    {
        end++;
    }
    part->name = (U32) (name - RExC_start);
    part->name_length = (U32) (end - name);
}

/* The modifiers of a (?...) ask for a character set, or for the default one.
 * This is not what becomes of it, as something that is read later can turn the
 * default into the rules of Unicode. */
static void
S_lint_charset(pTHX_ RExC_state_t *pRExC_state, const regex_charset charset)
{
    PERL_ARGS_ASSERT_LINT_CHARSET;

    if (LINT_NOTES) {
        pRExC_state->outline->charset = (U8) charset;
    }
}

/* What a \ and a digit, \g or \k at 'p' is */
static void
S_lint_backslash_ref(RExC_state_t *pRExC_state, struct lint_part *part,
                     const char *p)
{
    char *end = NULL;
    const char *digits = p + 1;
    const bool named = *digits == 'k';

    if (named) {
        digits += 2;
    }
    else if (*digits == 'g') {
        digits++;
        if (*digits == '{') {
            do {
                digits++;
            } while (isBLANK(*digits));
        }
    }

    part->kind = LINT_REF;
    const bool relative = ! named && *digits == '-';
    if (named || ! isDIGIT(digits[relative])) {
        S_lint_name(pRExC_state, part, digits);
        end = RExC_start + part->name + part->name_length;
    }
    else {
        const I32 number = S_backref_value(digits + relative, RExC_end, &end);
        if (   digits == p + 1 && number > 9 && number >= RExC_logical_npar
            && ! inRANGE(*digits, '8', '9'))
        {
            part->kind = LINT_TEXT;     /* An octal number */
            return;
        }
        if (! end) {    /* Too large, so an error */
            return;
        }
        part->number = relative ? RExC_logical_npar - number : number;
    }
    if (p[1] == 'k' || (p[1] == 'g' && p[2] == '{')) {
        while (isBLANK(*end)) {
            end++;
        }
        end++;
    }
    part->end = (U32) (end - RExC_start);
}

/* A call has its number or name at 'q' */
static void
S_lint_call(RExC_state_t *pRExC_state, struct lint_part *part, const char *q)
{
    const char * const digits = q + (*q == '+' || *q == '-');
    char *end;

    part->kind = LINT_CALL;
    part->number = 0;
    if (isDIGIT(*digits)) {
        const I32 number = S_backref_value(digits, RExC_end, &end);
        part->number = *q == '+' ? RExC_logical_npar + number - 1
                     : *q == '-' ? RExC_logical_npar - number
                     :             number;
    }
    else if (*q == '&' || *q == '>') {
        S_lint_name(pRExC_state, part, q + 1);
    }
}

/* What the '(' at 'p' opens.  It is not known yet if that is well-formed, but
 * nothing is asked of a pattern that is not. */
static void
S_lint_paren(RExC_state_t *pRExC_state, struct lint_part *part, const char *p)
{
    static const struct {
        const char *text;
        U8 length;
        U8 kind;
        bool clear_known;
        bool clear;
    } words[] = {
#define LINT_WORD(text, kind)  { STR_WITH_LEN(text), kind, false, false }
        LINT_WORD("pla", LINT_LOOK),
        LINT_WORD("plb", LINT_LOOK),
        LINT_WORD("nla", LINT_LOOK),
        LINT_WORD("nlb", LINT_LOOK),
        LINT_WORD("positive_lookahead", LINT_LOOK),
        LINT_WORD("positive_lookbehind", LINT_LOOK),
        LINT_WORD("negative_lookahead", LINT_LOOK),
        LINT_WORD("negative_lookbehind", LINT_LOOK),
        LINT_WORD("atomic", LINT_ATOMIC),
        LINT_WORD("sr", LINT_RUN),
        LINT_WORD("asr", LINT_RUN),
        LINT_WORD("script_run", LINT_RUN),
        LINT_WORD("atomic_script_run", LINT_RUN),
        { STR_WITH_LEN("clear_capture_mode"), LINT_GROUP, true, true },
        { STR_WITH_LEN("retain_capture_mode"), LINT_GROUP, true, false },
        LINT_WORD("fc", LINT_GROUP),
        LINT_WORD("fold_classes", LINT_GROUP),
        LINT_WORD("E", LINT_GROUP),
        LINT_WORD("EMPTY", LINT_GROUP),
        LINT_WORD("fb", LINT_TEST),
        LINT_WORD("fold_break", LINT_TEST),
        LINT_WORD("PRUNE", LINT_CUT),
        LINT_WORD("SKIP", LINT_CUT),
        LINT_WORD("THEN", LINT_CUT),
        LINT_WORD("COMMIT", LINT_CUT),
        LINT_WORD("ACCEPT", LINT_ACCEPT),
        LINT_WORD("F", LINT_FAIL),
        LINT_WORD("FAIL", LINT_FAIL)
#undef LINT_WORD
    };

    const char *q = p + 1;
    part->number = RExC_logical_npar;   /* If it is a capture */
    part->kind = LINT_DYNAMIC;          /* Unless found to be something else */

    if (*q == '*') {
        const char * const word = ++q;
        if (*q != '*') {    /* (**{...}) is like (??{...}) */
            part->kind = LINT_EFFECT;
        }
        while (q < RExC_end && *q != ':' && *q != ')') {
            q++;
        }
        for (unsigned int i = 0; i < C_ARRAY_LENGTH(words); i++) {
            if (   (STRLEN) (q - word) == words[i].length
                && memEQ(word, words[i].text, words[i].length))
            {
                part->kind = words[i].kind;
                part->clear_known = words[i].clear_known;
                part->clear = words[i].clear;
            }
        }
        if (part->kind == LINT_FAIL && *q == ':' && q[1] != ')') {
            part->kind = LINT_EFFECT;
        }
        part->is_atomic = part->kind == LINT_RUN && *word == 'a';
        part->is_negative = part->kind == LINT_LOOK && *word == 'n';
        if (*q == ':') {
            q++;
        }
    }
    else if (*q != '?') {
        part->kind = (RExC_flags & RXf_PMf_NOCAPTURE) ? LINT_GROUP
                                                      : LINT_CAPTURE;
    }
    else {
        q++;
        const char c = *q++;
        switch (c) {
            case ':':
                part->kind = LINT_GROUP;
                break;
            case '|':
                part->kind = LINT_RESET;
                break;
            case '>':
                part->kind = LINT_ATOMIC;
                break;
            case '=':
            case '!':
                part->kind = LINT_LOOK;
                part->is_negative = c == '!';
                break;
            case '[':
                part->kind = LINT_TEXT;
                break;
            case 'P':
                if (*q == '=') {
                    part->kind = LINT_REF;
                    S_lint_name(pRExC_state, part, q + 1);
                    part->end = part->name + part->name_length + 1;
                    return;
                }
                if (*q == '>') {
                    S_lint_call(pRExC_state, part, q);
                    break;
                }
                if (*q != '<') {
                    break;
                }
                q++;
                /* FALLTHROUGH */
            case '<':
            case '\'':
                if (q[-1] == '<' && (*q == '=' || *q == '!')) {
                    part->kind = LINT_LOOK;
                    part->is_negative = *q == '!';
                    q++;
                    break;
                }
                part->kind = LINT_CAPTURE;
                S_lint_name(pRExC_state, part, q);
                q += part->name_length + 1;
                break;
            case '(':
                if (*q == '?' || *q == '*') {
                    if (q[1] != '{') {
                        part->kind = LINT_IF_LOOK;
                        part->clear = RExC_clear_capture_mode;
                    }
                }
                else if (*q == 'R') {
                    part->kind = LINT_IF_CALLED;
                }
                else {
                    part->kind = *q == 'D' ? LINT_DEFINE : LINT_IF;
                }
                break;
            case '-':
                if (isDIGIT(*q)) {
                    S_lint_call(pRExC_state, part, q - 1);
                    break;
                }
                goto modifiers;
            case '{':
                part->kind = LINT_EFFECT;
                break;
            case '?':
                break;
            case '&': case 'R': case '+':
            case '0': case '1': case '2': case '3': case '4':
            case '5': case '6': case '7': case '8': case '9':
                S_lint_call(pRExC_state, part, q - 1);
                break;
            default:
              modifiers:
                part->kind = LINT_GROUP;
                while (q < RExC_end && q[-1] != ':') {
                    q++;
                }
                break;
        }
    }
    part->body = (U32) (q - RExC_start);
}

/* Begin a part of the current alternative.  begin_atom() says what it is, as
 * modifiers can stand before it. */
static void
S_lint_begin_part(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_BEGIN_PART;

    if (LINT_NOTES) {
        S_lint_open(aTHX_ pRExC_state, LINT_TEXT);
    }
}

static void
S_lint_begin_atom(pTHX_ RExC_state_t *pRExC_state, const char *p)
{
    PERL_ARGS_ASSERT_LINT_BEGIN_ATOM;

    if (! LINT_NOTES) {
        return;
    }

    const bool multiline = cBOOL(RExC_flags & RXf_PMf_MULTILINE);
    struct lint_outline * const outline = pRExC_state->outline;
    struct lint_part * const part = &outline->parts[outline->current];
    const U32 parent = part->parent;

    /* It can have been taken for a group, but was only (?i) */
    Zero(part, 1, struct lint_part);
    part->parent = parent;
    part->kind = LINT_TEXT;
    part->taken = 3;
    part->start = (U32) (p - RExC_start);
    part->end = part->start + 1;
    part->flags = RExC_flags & RXf_PMf_STD_PMMOD;
    part->folds_across = FOLD && ! FOLD_SIMPLE;
    part->strict = ASCII_FOLD_RESTRICTED;
    part->fold_classes = RExC_in_fold_classes;
    part->charset = outline->charset;   /* To be restored behind a group */

    switch (*p) {
        case '^':
            part->kind = multiline ? LINT_LINE_START : LINT_START;
            break;
        case '$':
            part->kind = multiline ? LINT_LINE_END : LINT_LAST_LINE;
            break;
        case '(':
            S_lint_paren(pRExC_state, part, p);
            break;
        case '\\':
            part->end++;
            switch (p[1]) {
                case 'A': part->kind = LINT_START;     break;
                case 'z': part->kind = LINT_END;       break;
                case 'Z': part->kind = LINT_LAST_LINE; break;
                case 'K': part->kind = LINT_KEEP;      break;
                case 'b': case 'B': case 'G':
                    part->kind = LINT_TEST;
                    break;
                case 'g': case 'k':
                case '1': case '2': case '3': case '4': case '5':
                case '6': case '7': case '8': case '9':
                    S_lint_backslash_ref(pRExC_state, part, p);
                    break;
            }
            break;
    }
}

static U32
S_lint_times(const U32 count, const U32 least)
{
    return least && count > LINT_MOST / least ? LINT_MOST : count * least;
}

/* If 'letter' is in what some character folds to, where that is more than one.
 * There are few enough of those to look at each. */
static bool
S_lint_in_fold(pTHX_ const UV letter, const bool strict)
{
    if (! strict) {
        return cBOOL(invlist_contains_cp_(PL_InMultiCharFold, letter));
    }

    /* /aa leaves some of the folds out, and gives others different letters */
    const UV * const ranges = invlist_array(PL_HasMultiCharFold);
    const UV ranges_len = invlist_len_(PL_HasMultiCharFold);
    for (UV i = 0; i + 1 < ranges_len; i += 2) {
        for (UV cp = ranges[i]; cp < ranges[i + 1]; cp++) {
            U8 fold[UTF8_MAXBYTES_CASE + 1];
            STRLEN len;

            (void) fold_for_compiling(cp, fold, &len,
                                   FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII);
            if (len == UTF8SKIP(fold)) {
                continue;
            }
            for (const U8 *p = fold; p < fold + len; p += UTF8SKIP(p)) {
                if (valid_utf8_to_uv(p, NULL) == letter) {
                    return true;
                }
            }
        }
    }
    return false;
}

/* The least that a character takes where one can match several that it folds
 * to.  Whether the letters around it make up such a fold is not asked. */
static U32
S_lint_weigh(pTHX_ const UV cp, const bool strict)
{
    U8 fold[UTF8_MAXBYTES_CASE + 1];
    STRLEN len;
    U32 taken = 0;

    if (   ! invlist_contains_cp_(PL_in_some_fold, cp)
        && ! invlist_contains_cp_(PL_InMultiCharFold, cp))
    {
        return 3;
    }

    (void) fold_for_compiling(cp, fold, &len,
                              FOLD_FLAGS_FULL
                              | (strict ? FOLD_FLAGS_NOMIX_ASCII : 0));
    for (const U8 *p = fold; p < fold + len; p += UTF8SKIP(p)) {
        taken += S_lint_in_fold(aTHX_ valid_utf8_to_uv(p, NULL), strict) ? 1 : 3;
    }
    return taken;
}

/* Note that the atom 'part' is these characters.  Only LINT_POINTS of them have
 * to be there, however large 'count' is. */
static void
S_lint_add_characters(pTHX_ struct lint_part *part, const UV *points,
                      const U32 count)
{
    if (! part->folds_across) {
        part->taken = S_lint_times(count, 3);
        return;
    }

    part->taken = 0;
    for (U32 i = 0; i < MIN(count, LINT_POINTS); i++) {
        part->taken += S_lint_weigh(aTHX_ points[i], part->strict);
    }
}

/* The atom is these characters, or nothing if 'count' is 0 */
static void
S_lint_characters(pTHX_ RExC_state_t *pRExC_state, const UV *points,
                  const U32 count)
{
    PERL_ARGS_ASSERT_LINT_CHARACTERS;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_part * const part = &LINT_PARTS[pRExC_state->outline->current];
    const char * const p = RExC_start + part->start;

    if (count == 0) {
        part->kind = LINT_NOTHING;
    }
    else if (part->kind == LINT_TEXT && ! LINT_IS_CLASS(p) && *p != '(') {
        S_lint_add_characters(aTHX_ part, points, count);
    }
}

/* The same for 'count' ASCII characters at 'text' */
static void
S_lint_word(pTHX_ RExC_state_t *pRExC_state, const char *text, const U32 count)
{
    PERL_ARGS_ASSERT_LINT_WORD;

    if (LINT_NOTES) {
        UV points[LINT_POINTS];

        for (U32 i = 0; i < MIN(count, LINT_POINTS); i++) {
            points[i] = UCHARAT(text + i);
        }
        S_lint_characters(aTHX_ pRExC_state, points, count);
    }
}

/* Lower what 'part' takes to the least that one of 'chars' does */
static void
S_lint_least_of(pTHX_ struct lint_part *part, SV *chars)
{
    SV * const lists[] = { PL_in_some_fold, PL_InMultiCharFold };
    for (unsigned i = 0; i < C_ARRAY_LENGTH(lists); i++) {
        SV *members = NULL;
        UV from, to;

        invlist_intersection_(lists[i], chars, &members);
        invlist_iterinit(members);
        while (part->taken > 1 && invlist_iternext(members, &from, &to)) {
            for (UV cp = from; cp <= to && part->taken > 1; cp++) {
                const U32 taken = S_lint_weigh(aTHX_ cp, part->strict);
                part->taken = MIN(part->taken, taken);
            }
        }
        invlist_iterfinish(members);
        SvREFCNT_dec_NN(members);
    }
}

/* The atom is a class with the characters from 'start' to 'end' written in it.
 * It takes what the shortest of its members does. */
static void
S_lint_class_range(pTHX_ RExC_state_t *pRExC_state, const UV start,
                   const UV end)
{
    PERL_ARGS_ASSERT_LINT_CLASS_RANGE;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_part * const part = &LINT_PARTS[pRExC_state->outline->current];
    part->has_single = true;
    if (! LINT_IS_CLASS(RExC_start + part->start) || ! part->folds_across) {
        return;
    }

    SV * const members = add_range_to_invlist_(NULL, start, end);
    S_lint_least_of(aTHX_ part, members);
    SvREFCNT_dec_NN(members);
}

/* The atom is a class with this sequence of characters in it.  One that takes
 * more than a character counts only if lint_class_end() finds no member that
 * takes one. */
static void
S_lint_class_sequence(pTHX_ RExC_state_t *pRExC_state, AV *sequence)
{
    PERL_ARGS_ASSERT_LINT_CLASS_SEQUENCE;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_part * const part = &LINT_PARTS[pRExC_state->outline->current];
    part->has_sequence = true;
    if (av_count(sequence) > 1) {
        part->sequences = MIN(2, part->sequences + 1);
        part->folds = part->folds || FOLD;
    }
    if (! LINT_IS_CLASS(RExC_start + part->start)) {
        return;
    }

    U32 taken = 0;
    for (Size_t i = 0; i < av_count(sequence) && taken < LINT_ENOUGH; i++) {
        taken += part->folds_across
                 ? S_lint_weigh(aTHX_ SvUV(AvARRAY(sequence)[i]), part->strict)
                 : 3;
    }
    part->taken = MIN(part->taken, taken);
    if (! part->sequence_takes || taken < part->sequence_takes) {
        part->sequence_takes = taken;
    }
}

/* The atom is a class with a \P{} in it that excludes sequences.  Each of those
 * is tried by itself, so it is a way to match apart from the other members.  It
 * matches one character, which can be a line feed. */
static void
S_lint_class_complement(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_CLASS_COMPLEMENT;

    if (LINT_NOTES) {
        struct lint_part * const part
                              = &LINT_PARTS[pRExC_state->outline->current];
        part->has_complement = true;
        part->sequences = MIN(2, part->sequences + 1);
    }
}

/* A character or a range is written in the class, which can be inverted */
static void
S_lint_class_written(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_CLASS_WRITTEN;

    if (LINT_NOTES && FOLD) {
        LINT_PARTS[pRExC_state->outline->current].folds = true;
    }
}

/* The class has been read, and all that is in it are sequences, complements of
 * those, or characters that lint_class_range() was told of */
static void
S_lint_class_end(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_CLASS_END;

    if (LINT_NOTES) {
        struct lint_part * const part
                              = &LINT_PARTS[pRExC_state->outline->current];
        if (   ! part->has_single && ! part->has_complement
            && part->sequence_takes && part->taken)
        {
            part->taken = part->sequence_takes;
        }
    }
}

/* The atom is a class, and not everything in it is written there as a character
 * or a range */
static void
S_lint_open_class(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_OPEN_CLASS;

    if (LINT_NOTES) {
        LINT_PARTS[pRExC_state->outline->current].is_open = true;
    }
}

/* The atom is a (?[ ]) with this operator in it */
static void
S_lint_set_operator(pTHX_ RExC_state_t *pRExC_state, const char op)
{
    PERL_ARGS_ASSERT_LINT_SET_OPERATOR;

    if (LINT_NOTES && op != '+' && op != '|') {
        LINT_PARTS[pRExC_state->outline->current].is_computed = true;
    }
}

/* In a (*fold_classes:...) a class can match one letter of a fold.  Unless all
 * of it is written there, and none of that is a sequence, it is not asked
 * whether it has such a letter. */
static void
S_lint_fold_class(struct lint_part *part)
{
    if (   part->fold_classes && part->folds_across
        && (   part->is_open || part->is_computed
            || (part->has_single && part->has_sequence)))
    {
        part->taken = MIN(part->taken, 1);
    }
}

/* The atom is a (?[ ]) with this result, from finish_regex_set().  A character
 * in it is tested whole, but for one in a (*fold_classes:...).  There, and where
 * the sequences have full folds, each position of a sequence has the characters
 * with one fold, and can match a part of a longer one. */
static void
S_lint_set(pTHX_ RExC_state_t *pRExC_state, SV *set)
{
    PERL_ARGS_ASSERT_LINT_SET;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_part * const part = &LINT_PARTS[pRExC_state->outline->current];
    AV *sequences;
    bool negated;
    SV * const chars = regex_set_parts(set, &sequences, &negated);
    /* The sequences of a negated set are what does not match */
    const bool has_sequence = sequences && ! negated && av_count(sequences) > 0;

    const bool only_sequences =    has_sequence && invlist_len_(chars) == 0
                                && ! S_regex_set_guarded(aTHX_ set);
    const bool in_fold_classes = part->fold_classes && part->folds_across;
    const bool has_letters = in_fold_classes || SET_SEQUENCES_FOLD_FULL;

    if (only_sequences) {
        part->taken = LINT_ENOUGH;
    }
    if (in_fold_classes && ! (only_sequences && part->is_computed)) {
        S_lint_least_of(aTHX_ part, chars);
        S_lint_fold_class(part);
    }
    if (! has_sequence) {
        part->sequences = 0;
        return;
    }

    /* An operator can leave no character over, but the test for one stays if
     * its operands have such a part */
    part->sequences = 1 + (regex_set_singles(set) != SINGLES_NONE);

    for (Size_t i = 0; i < av_count(sequences); i++) {
        AV * const sequence = MUTABLE_AV(AvARRAY(sequences)[i]);
        const Size_t length = S_sequence_length(aTHX_ sequence);
        U32 taken = 0;

        /* One that is written twice is in the set once */
        if (   part->sequences < 2
            && ! S_same_set_sequence(aTHX_ sequence,
                                     MUTABLE_AV(AvARRAY(sequences)[0])))
        {
            part->sequences = 2;
        }

        for (Size_t j = 0; j < length && taken < LINT_ENOUGH; j++) {
            SV * const letter = AvARRAY(sequence)[j];
            taken += has_letters && invlist_len_(letter) > 0
                     ? S_lint_weigh(aTHX_ invlist_lowest(letter), part->strict)
                     : 3;
        }
        part->taken = MIN(part->taken, taken);
    }
}

/* If the atom is a \N{...} with more than one character, note them.  The
 * compiler reads those in a text that it makes itself. */
static void
S_lint_sequence(pTHX_ RExC_state_t *pRExC_state, struct lint_part *part)
{
    const char *p = RExC_start + part->start;
    UV points[LINT_POINTS];
    U32 count = 0;

    if (part->kind != LINT_TEXT || ! memBEGINs(p, RExC_end - p, "\\N{")) {
        return;
    }
    for (p += 3; p < RExC_end && isBLANK_A(*p); p++) { }
    if (! memBEGINs(p, RExC_end - p, "U+")) {

        /* A name that toke.c did not see.  It has been looked up by now, but
         * for one that is not a name of anything. */
        const char *end = (const char *) memchr(p, '}', RExC_end - p);
        while (end && end > p && isBLANK_A(end[-1])) {
            end--;
        }

        SV ** const value = end && RExC_unlexed_names
                            ? hv_fetch(RExC_unlexed_names, p, end - p, 0)
                            : NULL;
        if (value) {
            STRLEN len;
            const U8 *at = (const U8 *) SvPV(*value, len);
            const U8 * const at_end = at + len;

            for (; at < at_end; count++) {
                STRLEN bytes = 1;
                const UV cp = SvUTF8(*value) ? valid_utf8_to_uv(at, &bytes)
                                             : *at;
                if (count < LINT_POINTS) {
                    points[count] = cp;
                }
                at += bytes;
            }
        }
        if (count > 1) {
            S_lint_add_characters(aTHX_ part, points, count);
        }
        return;
    }
    p += 2;
    while (p < RExC_end) {
        STRLEN len = RExC_end - p;
        I32 flags = PERL_SCAN_SILENT_ILLDIGIT | PERL_SCAN_DISALLOW_PREFIX
                                    | PERL_SCAN_ALLOW_MEDIAL_UNDERSCORES_ONLY;
        const UV cp = grok_hex(p, &len, &flags, NULL);

        if (count < LINT_POINTS) {
            points[count] = UNI_TO_NATIVE(cp);
        }
        count++;
        p += len;
        if (len == 0 || p >= RExC_end || *p != '.') {
            break;
        }
        p++;
    }
    if (count > 1) {
        S_lint_add_characters(aTHX_ part, points, count);
    }
}

/* The atom has a quantifier.  RExC_parse is behind the count, at the '?' or '+'
 * if there is one. */
static void
S_lint_quantifier(pTHX_ RExC_state_t *pRExC_state, const I32 min, const I32 max)
{
    PERL_ARGS_ASSERT_LINT_QUANTIFIER;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_part * const part = &LINT_PARTS[pRExC_state->outline->current];
    part->quantified = true;
    part->min = min;
    part->max = max;
    part->anchor = part->end;
    part->end = (U32) (RExC_parse - RExC_start);
    if (*RExC_parse == '?' || *RExC_parse == '+') {
        part->suffix = (U8) *RExC_parse;
        part->end++;
    }
    if (! part->clear_known) {
        part->clear = RExC_clear_capture_mode;
    }
}

/* If there is nothing in the parts from 'id' to 'end' that is matched elsewhere,
 * runs code or ends the match.  A (?(DEFINE)...) is not matched where it
 * stands. */
static bool
S_lint_is_calm(const struct lint_part *parts, U32 id, const U32 end)
{
    while (id < end) {
        if (inRANGE(parts[id].kind, LINT_EFFECT, LINT_DYNAMIC)) {
            return false;
        }
        id = parts[id].kind == LINT_DEFINE ? parts[id].after : id + 1;
    }
    return true;
}

/* If the text at 'p' is an escape or a '.' that stands for a set of characters or
 * a longer unit, for which /i makes no difference */
static bool
S_lint_is_set_escape(const RExC_state_t *pRExC_state,
                     const char *p, const char *end)
{
    if (*p != '\\') {
        return *p == '.';
    }
    if (p[1] == 'N') {      /* \N{3} has a quantifier, and \N{U+41} is a letter */
        return p[2] != '{'
            || S_regcurly_extended(p + 2, end, NULL,
                                   NUREX_ACTIVE(pRExC_state), cBOOL(UTF));
    }
    return cBOOL(memCHRs("dDhHsSvVwWRX", p[1]));
}

/* If some of the parts from 'id' to 'end' match by the folds of characters */
static bool
S_lint_has_fold(const RExC_state_t *pRExC_state, U32 id, const U32 end)
{
    const struct lint_part * const parts = LINT_PARTS;

    while (id < end) {
        const struct lint_part * const part = &parts[id];
        const bool fold = cBOOL(part->flags & RXf_PMf_FOLD);
        const char * const p = RExC_start + part->start;

        if (part->kind == LINT_REF && fold) {
            return true;
        }
        if (part->kind == LINT_TEXT) {
            const bool is_class = LINT_IS_CLASS(p) || *p == '(';
            if (   part->folds
                || (fold && (  is_class
                             ? part->fold_classes && part->folds_across
                             : ! S_lint_is_set_escape(pRExC_state, p,
                                                      RExC_end))))
            {
                return true;
            }
        }
        id = part->kind == LINT_DEFINE && part->after ? part->after : id + 1;
    }
    return false;
}

/* If the way that the current part is written shows that it can match in one way
 * at most at any place, so that a '+' behind a count does nothing.  A quantifier
 * that it has is not counted.  Under /i a character can match a part of what
 * another one does, so then the answer is no. */
static bool
S_lint_has_one_way(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_HAS_ONE_WAY;

    if (! LINT_NOTES || FOLD) {
        return false;
    }

    const struct lint_part * const parts = LINT_PARTS;
    const U32 body = pRExC_state->outline->current;
    const U32 end = pRExC_state->outline->count;
    U32 id = body;

    while (id < end) {
        const struct lint_part * const part = &parts[id];

        /* These are not known yet for the current part */
        const U32 after = id == body ? end : part->after;
        const bool quantified = id != body && part->quantified;

        if (quantified && part->suffix != '+') {
            return false;
        }
        if (   quantified || part->kind == LINT_ATOMIC || part->kind == LINT_LOOK
            || part->is_atomic)
        {
            /* It gives the first way it finds, or none */
            if (! S_lint_is_calm(parts, id, after)) {
                return false;
            }
            id = after;
            continue;
        }

        switch ((enum lint_kind) part->kind) {
            case LINT_ARM: {
                const struct lint_part * const group = &parts[part->parent];
                const U32 group_end = part->parent == body ? end : group->after;

                /* A conditional has only one that can be tried */
                if (part->after < group_end && LINT_IS_GROUP(group)) {
                    return false;
                }
                id++;
                break;
            }
            case LINT_TEXT: {
                const bool is_class = LINT_IS_CLASS(RExC_start + part->start);
                if (  part->sequences
                    + (is_class && (part->has_single || part->is_open)) > 1)
                {
                    return false;
                }
                id = after;
                break;
            }
            case LINT_EFFECT:
            case LINT_CUT:
            case LINT_ACCEPT:
            case LINT_CALL:
            case LINT_DYNAMIC:
                return false;
            case LINT_DEFINE:
                id = after;
                break;
            default:
                id++;
                break;
        }
    }
    return ! S_lint_has_fold(pRExC_state, body, end);
}

/* If something in the current part takes text.  A class without a member, as
 * [^\s\S], does by this, though the compiler makes nothing of it that has a
 * width. */
static bool
S_lint_takes_text(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_LINT_TAKES_TEXT;

    if (! LINT_NOTES) {
        return false;
    }

    const struct lint_outline * const outline = pRExC_state->outline;
    U32 id = outline->current;
    while (id < outline->count) {
        const struct lint_part * const part = &outline->parts[id];
        if (part->kind == LINT_TEXT || part->kind == LINT_REF) {
            if (! part->quantified || part->max > 0) {
                return true;
            }
        }
        else if (   id != outline->current
                 && (   part->kind == LINT_LOOK || part->kind == LINT_DEFINE
                     || (part->quantified && part->max == 0)))
        {
            id = part->after;
            continue;
        }
        else if (part->kind == LINT_LOOK || part->kind == LINT_DEFINE) {
            return false;
        }
        id++;
    }
    return false;
}

/* The end of a part that was begun with begin_part().  There was none, but only
 * modifiers, if 'is_part' is false. */
static void
S_lint_end_part(pTHX_ RExC_state_t *pRExC_state, const bool is_part)
{
    PERL_ARGS_ASSERT_LINT_END_PART;

    if (! LINT_NOTES) {
        return;
    }

    struct lint_outline * const outline = pRExC_state->outline;
    const U32 id = outline->current;
    struct lint_part * const part = &outline->parts[id];
    outline->current = part->parent;
    if (! is_part) {
        outline->count = id;
        return;
    }
    S_lint_sequence(aTHX_ pRExC_state, part);
    if (part->kind == LINT_TEXT && RExC_start[part->start] != '(') {
        S_lint_fold_class(part);
    }
    if (! LINT_HAS_PARTS(part)) {   /* A (?[ ]) can have read some */
        for (U32 inner = id + 1; inner < outline->count; inner++) {
            part->folds = part->folds || outline->parts[inner].folds;
        }
        outline->count = id + 1;
    }
    part->after = outline->count;
    outline->charset = part->charset;
}

/* What is known of a part once what is in it has been looked at */
static void
S_lint_sum_up(struct lint_part *part)
{
    part->calm = part->calm && ! inRANGE(part->kind, LINT_EFFECT, LINT_DYNAMIC);

    switch ((enum lint_kind) part->kind) {
        case LINT_ARM:
            return;
        case LINT_TEXT:
            part->least = part->taken;
            part->offers_text = true;
            break;
        case LINT_REF:
            part->can_be_empty = part->offers_text = true;
            break;
        case LINT_CALL:
        case LINT_DYNAMIC:
            break;
        case LINT_NOTHING:
        case LINT_KEEP:
        case LINT_DEFINE:
            part->zero_width = part->can_be_empty = true;
            part->offers_text = false;
            part->least = 0;
            part->first = LINT_ALWAYS_EMPTY;
            part->vanishes = part->kind == LINT_NOTHING;
            if (part->kind == LINT_DEFINE) {
                part->calm = true;
            }
            break;
        case LINT_FAIL:
        case LINT_EFFECT:
        case LINT_CUT:
        case LINT_ACCEPT:
            part->zero_width = part->can_be_empty = true;
            break;
        case LINT_START:
        case LINT_LINE_START:
        case LINT_END:
        case LINT_LAST_LINE:
        case LINT_LINE_END:
        case LINT_TEST:
        case LINT_LOOK:
            part->zero_width = part->can_be_empty = true;
            part->offers_text = false;
            part->least = 0;
            part->first = LINT_EMPTY_IF_ANY;
            part->vanishes = false;
            part->all_open = part->some_open
                = part->kind == LINT_START || part->kind == LINT_LINE_START;
            part->all_close = part->some_close
                = inRANGE(part->kind, LINT_END, LINT_LINE_END);
            break;
        case LINT_GROUP:
        case LINT_RESET:
        case LINT_CAPTURE:
        case LINT_ATOMIC:
        case LINT_RUN:
            if (! part->has_arm) {      /* Read as a whole, as (*atomic:) */
                part->zero_width = part->can_be_empty = true;
                part->vanishes = true;
                part->first = LINT_ALWAYS_EMPTY;
            }
            part->vanishes = part->vanishes && (   part->kind == LINT_GROUP
                                                || part->kind == LINT_RESET);
            if (part->kind == LINT_CAPTURE) {
                part->captures++;
            }
            if (part->kind == LINT_RUN) {
                part->first = LINT_UNKNOWN;
            }
            break;
        case LINT_IF:
        case LINT_IF_LOOK:
        case LINT_IF_CALLED:
            part->vanishes = false;
            part->all_open = part->some_open = false;
            part->all_close = part->some_close = false;
            if (part->kind == LINT_IF_CALLED) {
                part->first = LINT_UNKNOWN;
                part->offers_text = false;
            }
            break;
    }

    if (! part->quantified) {
        return;
    }

    const bool lazy = part->suffix == '?';
    const bool never = part->max < part->min;
    const bool stops = lazy || part->max == part->min || ! part->clear;

    part->idle =   part->zero_width && ! part->captures
                && part->min == 0 && part->max > 0 && part->max < REG_INFTY;

    if (never) {
        part->first = LINT_UNKNOWN;
    }
    else if (part->max == 0 || (part->min == 0 && lazy)) {
        part->first = LINT_ALWAYS_EMPTY;
    }
    else if (part->first == LINT_ALWAYS_EMPTY) {
        if (! stops) {
            part->first = LINT_UNKNOWN;
        }
    }
    else if (part->first == LINT_EMPTY_IF_ANY && ! part->zero_width) {
        if (! stops || part->min > 1) {
            part->first = LINT_UNKNOWN;
        }
        else if (part->min == 0) {
            part->first = LINT_ALWAYS_EMPTY;
        }
    }

    part->body_empty = part->can_be_empty;
    part->can_be_empty = part->can_be_empty || part->min == 0;
    part->zero_width = part->zero_width || part->max == 0;
    part->offers_text = part->offers_text && part->max > 0;
    part->vanishes = false;
    part->all_open = part->some_open = false;
    part->all_close = part->some_close = false;
    part->least = S_lint_times((U32) part->min, part->least);
}

/* Add what is known of 'part' to what is known of the one it is in.  The last
 * one inside comes first. */
static void
S_lint_add_to(struct lint_part *part, struct lint_part *parent)
{
    parent->calm = parent->calm && part->calm;
    parent->captures += part->captures;

    if (parent->kind == LINT_ARM) {
        part->is_last = parent->vanishes;
        if (parent->vanishes) {
            parent->all_close = part->all_close;
            parent->some_close = part->some_close;
        }
        if (! part->vanishes) {
            parent->all_open = part->all_open;
            parent->some_open = part->some_open;
        }

        parent->least = MIN(LINT_MOST, parent->least + part->least);
        parent->vanishes = parent->vanishes && part->vanishes;
        parent->offers_text = parent->offers_text || part->offers_text;
        parent->can_be_empty = parent->can_be_empty && part->can_be_empty;

        if (part->first == LINT_UNKNOWN || parent->first == LINT_UNKNOWN) {
            parent->first = LINT_UNKNOWN;
        }
        else if (parent->first == LINT_EMPTY_IF_ANY && ! part->zero_width) {
            /* If what follows fails here, this part can take more */
            parent->first = LINT_UNKNOWN;
        }
        else {
            parent->first = MIN(parent->first, part->first);
        }
        parent->zero_width = parent->zero_width && part->zero_width;
        return;
    }

    if (part->kind != LINT_ARM) {   /* What a conditional tests */
        return;
    }

    const bool is_if = parent->kind == LINT_IF || parent->kind == LINT_IF_LOOK
                                               || parent->kind == LINT_IF_CALLED;
    if (! parent->has_arm) {
        parent->has_arm = true;
        parent->least = part->least;
        parent->zero_width = part->zero_width;
        parent->can_be_empty = part->can_be_empty;
        parent->offers_text = part->offers_text;
        parent->vanishes = part->vanishes;
        parent->first = part->first;
        parent->all_open = part->all_open;
        parent->some_open = part->some_open;
        parent->all_close = part->all_close;
        parent->some_close = part->some_close;
        return;
    }

    if (is_if) {
        parent->first = MIN(parent->first, part->first);
        parent->offers_text = parent->offers_text || part->offers_text;
    }
    else {
        /* Where one that is always empty comes first, what follows it is only
         * tried if something behind the group fails */
        parent->offers_text =    part->offers_text
                              || (   part->first != LINT_ALWAYS_EMPTY
                                  && parent->offers_text);
        if (part->first != LINT_EMPTY_IF_ANY) {
            parent->first = part->first;
        }
    }
    parent->least = MIN(parent->least, part->least);
    parent->zero_width = parent->zero_width && part->zero_width;
    parent->can_be_empty = parent->can_be_empty || part->can_be_empty;
    parent->vanishes = false;
    parent->all_open = parent->all_open && part->all_open;
    parent->some_open = parent->some_open || part->some_open;
    parent->all_close = parent->all_close && part->all_close;
    parent->some_close = parent->some_close || part->some_close;
}

/* Fill in what is known of each part, from the last to the first, so that what
 * is in a part comes before it */
static void
S_lint_measure(struct lint_outline *outline)
{
    for (U32 id = 0; id < outline->count; id++) {
        struct lint_part * const part = &outline->parts[id];
        part->calm = true;
        if (part->kind == LINT_ARM) {
            part->zero_width = part->can_be_empty = part->vanishes = true;
            part->first = LINT_ALWAYS_EMPTY;
        }
    }

    for (U32 id = outline->count; id-- > 0; ) {
        struct lint_part * const part = &outline->parts[id];

        if (inRANGE(part->kind, LINT_IF, LINT_IF_CALLED)) {

            /* Without a second part it is empty */
            U32 arms = 0;
            for (U32 child = id + 1; child < part->after;
                 child = outline->parts[child].after)
            {
                arms += outline->parts[child].kind == LINT_ARM;
            }
            if (arms < 2) {
                part->least = 0;
                part->can_be_empty = true;
            }
        }

        S_lint_sum_up(part);
        if (id) {
            S_lint_add_to(part, &outline->parts[part->parent]);
        }
    }
}

/* If the text from 'start' to 'p' would be read in another way with 'next' right
 * behind it, where there is a gap now: under /x, \1 2 is not \12.  It does no
 * harm to say so where it isn't true. */
static bool
S_lint_gap_matters(const char *start, const char *p, const char *next)
{
    const char *q = p;

    /* A gap in {1 2} or [[ :alpha:]] matters too, but those are refused by
     * themselves.  That leaves a backslash, a letter or digit, and what belongs
     * to it. */
    if (*next != '{' && ! isXDIGIT(*next)) {
        return false;
    }
    while (q > start && isWORDCHAR_A(q[-1])) {
        q--;
    }
    if (q - start > 2 && q[-1] == '-' && q[-2] == 'g') {
        q -= 2;     /* \g-1 */
    }
    if (q == p) {
        return false;
    }

    /* In \\1 the backslash is a character, and not of the 1 */
    const char *before = q;
    while (before > start && before[-1] == '\\') {
        before--;
    }
    if ((q - before) % 2 == 0) {
        return false;
    }
    if (*next == '{') {
        return p == q + 1 && memCHRs("BNPbgkopx", *q);
    }
    if (*q == 'x') {
        return p - q < 3;
    }
    return isDIGIT(*next) && (*q == 'g' || isDIGIT(*q));
}

/* Add the text of 'arm' to 'key', without what is no part of the pattern.  The
 * gaps before *gap are not in it, nor in what comes behind it. */
static void
S_lint_add_text(pTHX_ RExC_state_t *pRExC_state, SV *key,
                const struct lint_part *arm, Size_t *gap)
{
    SV * const sv = pRExC_state->outline->gaps;
    const struct lint_gap * const gaps
                            = sv ? (const struct lint_gap *) SvPVX(sv) : NULL;
    const Size_t count = sv ? SvCUR(sv) / sizeof(*gaps) : 0;
    U32 from = arm->start;

    while (*gap < count && gaps[*gap].end <= from) {
        (*gap)++;
    }
    for (Size_t i = *gap; i < count && gaps[i].start < arm->end; i++) {
        if (gaps[i].start > from) {
            sv_catpvn_nomg(key, RExC_start + from, gaps[i].start - from);
        }
        from = MIN(gaps[i].end, arm->end);
        if (   from < arm->end
            && S_lint_gap_matters(RExC_start + arm->start,
                                  RExC_start + MAX(gaps[i].start, arm->start),
                                  RExC_start + from))
        {
            sv_catpvs_nomg(key, "\n");
        }
    }
    sv_catpvn_nomg(key, RExC_start + from, arm->end - from);
}

/* Refuse the pattern if two alternatives of a group are the same.  It does not
 * matter what else is in the pattern. */
static void
S_lint_same_alternative(pTHX_ RExC_state_t *pRExC_state)
{
    const struct lint_outline * const outline = pRExC_state->outline;
    HV *seen = NULL;
    SV *key = NULL;
    Size_t gap = 0;     /* The first one that can be in the group */

    for (U32 id = 0; id < outline->count; id++) {
        const struct lint_part * const group = &outline->parts[id];
        if (   ! LINT_IS_GROUP(group) || ! group->has_arm
            || outline->parts[id + 1].after == group->after)
        {
            continue;
        }

        if (seen) {
            hv_clear(seen);
        }
        else {
            seen = MUTABLE_HV(sv_2mortal(MUTABLE_SV(newHV())));
            key = sv_newmortal();
        }

        Size_t arm_gap = gap;
        for (U32 child = id + 1; child < group->after;
             child = outline->parts[child].after)
        {
            const struct lint_part * const arm = &outline->parts[child];

            /* Two with a capture each are not the same, unless they set the
             * same one */
            if (arm->captures && group->kind != LINT_RESET) {
                continue;
            }

            sv_setpvf(key, "%x,%x,%x,", (unsigned) arm->flags,
                                        (unsigned) arm->charset,
                                        (unsigned) arm->fold_classes);
            S_lint_add_text(aTHX_ pRExC_state, key, arm, &arm_gap);
            if (child == id + 1) {
                gap = arm_gap;
            }
            if (hv_exists_ent(seen, key, 0)) {
                FAIL_lint(RExC_start + arm->end,
                          "Alternative is the same as an earlier one");
                return;
            }
            (void) hv_store_ent(seen, key, &PL_sv_yes, 0);
        }
    }
}

/* If a capture made in the part 'id' can still be set behind that */
static bool
S_lint_keeps_captures(const struct lint_part *parts, const U32 id)
{
    const struct lint_part * const part = &parts[id];
    const struct lint_part * const parent = &parts[part->parent];

    if (part->kind == LINT_DEFINE || (part->quantified && part->max == 0)) {
        return false;
    }
    if (part->kind != LINT_LOOK || ! part->is_negative) {
        return true;
    }

    /* A negative lookaround that a conditional tests has matched its body when
     * the 'no' alternative is tried.  In clear mode what that set is gone. */
    return parent->kind == LINT_IF_LOOK && ! parent->clear;
}

/* If the capture 'id' can be set when the reference 'ref' is tried.  This goes
 * by how the pattern is written, and not by what could match. */
static bool
S_lint_can_be_set(const struct lint_outline *outline, const U32 id,
                  const U32 ref)
{
    const struct lint_part * const parts = outline->parts;

    /* Go outwards for as long as the capture stays set */
    for (U32 inner = id; S_lint_keeps_captures(parts, inner);
         inner = parts[inner].parent)
    {
        const struct lint_part * const part = &parts[inner];

        if (inRANGE(ref, inner, part->after - 1)) {
            if (part->quantified && part->max > 1) {
                return true;    /* In an earlier round */
            }
        }
        else if (inner < ref && ref < parts[part->parent].after) {
            const U8 around = parts[part->parent].kind;

            if (around == LINT_ARM) {
                return true;
            }
            if (around == LINT_IF_LOOK && part->kind == LINT_LOOK) {
                const bool in_yes = ref < parts[part->after].after;
                if (in_yes != part->is_negative) {
                    return true;
                }
            }
        }
        if (inner == 0) {
            break;
        }
    }
    return false;
}

/* If the part at 'capture' has the name that 'ref' is to */
static bool
S_lint_has_name(const RExC_state_t *pRExC_state,
                const struct lint_part *capture, const struct lint_part *ref)
{
    return    capture->kind == LINT_CAPTURE
           && capture->name_length == ref->name_length
           && memEQ(RExC_start + capture->name, RExC_start + ref->name,
                    ref->name_length);
}

/* If the part 'id' is a reference to a group that cannot have matched.  One
 * that can be left out is not, as in (a\1?), nor is one in a (?(DEFINE)...). */
static bool
S_lint_is_dead_reference(const RExC_state_t *pRExC_state, const U32 id)
{
    const struct lint_outline * const outline = pRExC_state->outline;
    const struct lint_part * const parts = outline->parts;
    const struct lint_part * const ref = &parts[id];

    for (U32 outer = id; outer; outer = parts[outer].parent) {
        if (   parts[outer].kind == LINT_DEFINE
            || (parts[outer].quantified && parts[outer].min == 0))
        {
            return false;
        }
    }

    for (U32 other = 1; other < outline->count; other++) {
        const struct lint_part * const capture = &parts[other];
        if (   (ref->name_length
                ? S_lint_has_name(pRExC_state, capture, ref)
                : capture->kind == LINT_CAPTURE && capture->number == ref->number)
            && S_lint_can_be_set(outline, other, id))
        {
            return false;
        }
    }
    if (! ref->name_length) {
        return true;
    }

    /* In a (?|...) a group without the name can have the same number */
    for (U32 named = 1; named < outline->count; named++) {
        if (! S_lint_has_name(pRExC_state, &parts[named], ref)) {
            continue;
        }
        for (U32 other = 1; other < outline->count; other++) {
            if (   parts[other].kind == LINT_CAPTURE
                && parts[other].number == parts[named].number
                && S_lint_can_be_set(outline, other, id))
            {
                return false;
            }
        }
    }
    return true;
}

/* Tell a part or an alternative of 'parent' where it stands */
static void
S_lint_place(struct lint_part *part, struct lint_part *parent)
{
    part->elsewhere = parent->elsewhere || parent->kind == LINT_IF_CALLED
                                        || parent->kind == LINT_DEFINE;

    if (parent->kind == LINT_ARM) {
        part->after_empty = parent->after_empty;
        part->is_last = part->is_last && parent->is_last;

        parent->after_empty = parent->after_empty && part->can_be_empty;
        return;
    }

    if (parent->kind == LINT_LOOK || part->kind != LINT_ARM) {

        /* The text of a lookaround is not that of what is round it */
        part->after_empty = true;
        return;
    }

    part->after_empty = parent->after_empty;
    part->is_last = parent->is_last && ! parent->quantified
                                    && parent->kind != LINT_RUN;
}

/* What is taken by a part and by the one that is read next */
static struct lint_width
S_lint_in_turn(const struct lint_width one, const struct lint_width next)
{
    const struct lint_width both = {
        (U8) MIN(LINT_ENOUGH, one.pass + next.pass),
        (U8) MIN(one.stop, one.pass + next.stop),
        (U8) MIN(one.accept, one.pass + next.accept)
    };
    return both;
}

static struct lint_width
S_lint_either(const struct lint_width one, const struct lint_width other)
{
    const struct lint_width least = { MIN(one.pass, other.pass),
                                      MIN(one.stop, other.stop),
                                      MIN(one.accept, other.accept) };
    return least;
}

/* An (*ACCEPT) in the part ends only the part, so it is a way past it.  That takes
 * what is before the verb, which is what 'part->right' knows of. */
static void
S_lint_close(struct lint_part *part)
{
    const U8 accept = part->right.accept;

    part->left.pass = MIN(part->left.pass, accept);
    part->right.pass = MIN(part->right.pass, accept);
    part->left.accept = part->right.accept = LINT_ENOUGH;
}

/* The same where 'rest' is taken past the part */
static U8
S_lint_with_rest(const struct lint_width width, const U8 rest)
{
    const U8 end = MIN(width.stop, width.accept);
    return (U8) MIN(end, width.pass + rest);
}

/* Find the group that each call is to */
static void
S_lint_find_targets(const RExC_state_t *pRExC_state)
{
    const struct lint_outline * const outline = pRExC_state->outline;
    struct lint_part * const parts = outline->parts;

    for (U32 id = 1; id < outline->count; id++) {
        struct lint_part * const call = &parts[id];
        if (call->kind != LINT_CALL) {
            continue;
        }
        call->target = call->number || call->name_length ? id : 0;

        U32 number = call->number;
        for (U32 i = 1; call->name_length && i < outline->count; i++) {
            if (   parts[i].kind == LINT_CAPTURE
                && parts[i].name_length == call->name_length
                && memEQ(RExC_start + parts[i].name, RExC_start + call->name,
                         call->name_length))
            {
                number = parts[i].number;
                break;
            }
        }
        for (U32 i = outline->count; number && --i > 0; ) {
            if (parts[i].kind == LINT_CAPTURE && parts[i].number == number) {
                parts[i].is_called = true;
                call->target = i;       /* The first is found last */
            }
        }
    }
}

/* Work out how much text each part takes, from the last to the first.  Returns
 * true if a call takes more than was known when this began. */
static bool
S_lint_measure_widths(struct lint_outline *outline)
{
    static const struct lint_width nothing = { 0, LINT_ENOUGH, LINT_ENOUGH };
    static const struct lint_width no_way = { LINT_ENOUGH, LINT_ENOUGH,
                                               LINT_ENOUGH };
    static const struct lint_width cut = { 0, 0, LINT_ENOUGH };
    static const struct lint_width accept = { 0, LINT_ENOUGH, 0 };
    struct lint_part * const parts = outline->parts;
    bool more = false;

    for (U32 id = 0; id < outline->count; id++) {
        parts[id].left = parts[id].right
                       = parts[id].kind == LINT_ARM ? nothing : no_way;
        parts[id].arms = 0;
    }

    for (U32 id = outline->count; id-- > 0; ) {
        struct lint_part * const part = &parts[id];

        if (part->kind == LINT_CUT) {
            part->left = part->right = cut;
        }
        else if (part->kind == LINT_ACCEPT) {
            part->left = part->right = accept;
        }
        else if (part->kind == LINT_TEXT || part->kind == LINT_CALL) {
            part->left = nothing;
            part->left.pass = part->kind == LINT_TEXT
                            ? (U8) MIN(LINT_ENOUGH, part->taken)
                            : parts[part->target].call_takes;
            part->right = part->left;
        }
        else if (   part->kind == LINT_LOOK || part->kind == LINT_DEFINE
                 || (part->kind != LINT_ARM && part->arms == 0))
        {
            part->left = part->right = nothing;
        }
        else if (   part->arms == 1
                 && (   part->kind == LINT_DYNAMIC
                     || inRANGE(part->kind, LINT_IF, LINT_IF_CALLED)))
        {
            /* The second alternative is empty */
            part->left = S_lint_either(part->left, nothing);
            part->right = S_lint_either(part->right, nothing);
        }

        if (part->kind == LINT_ATOMIC || part->is_atomic) {
            S_lint_close(part);
        }

        if (part->kind == LINT_CAPTURE || id == 0) {
            const U8 takes = S_lint_with_rest(part->right, 0);
            if (takes > part->call_takes) {
                part->call_takes = takes;
                more = true;
            }
        }
        if (id == 0) {
            break;
        }

        if (part->quantified) {
            part->left.pass = (U8) MIN(LINT_ENOUGH,
                             S_lint_times((U32) part->min, part->left.pass));
            part->right.pass = (U8) MIN(LINT_ENOUGH,
                             S_lint_times((U32) part->min, part->right.pass));
            if (part->max == 0) {
                part->left.stop = part->right.stop = LINT_ENOUGH;
                part->left.accept = part->right.accept = LINT_ENOUGH;
            }
            if (part->suffix == '+') {
                S_lint_close(part);
            }
        }

        struct lint_part * const parent = &parts[part->parent];
        if (parent->kind == LINT_ARM) {
            part->rest = parent->right;
            parent->right = S_lint_in_turn(part->right, parent->right);
            parent->left = S_lint_in_turn(parent->left, part->left);
        }
        else if (part->kind == LINT_ARM) {
            parent->left = S_lint_either(parent->left, part->left);
            parent->right = S_lint_either(parent->right, part->right);
            parent->arms = MIN(2, parent->arms + 1);
        }
    }
    return more;
}

/* Refuse an anchor that cannot match for what is always taken before it or
 * behind it, and return true.  A verb with which the match or the attempt can
 * end hides what is on the other side of it, but an (*ACCEPT) does so only in the
 * part that it ends.  What is in a lookaround, or in a
 * group that is called, does not see what is round that. */
static bool
S_lint_check_anchors(pTHX_ RExC_state_t *pRExC_state)
{
    struct lint_outline * const outline = pRExC_state->outline;
    struct lint_part * const parts = outline->parts;
    U32 first = 1;

    while (   first < outline->count && parts[first].kind != LINT_START
           && parts[first].kind != LINT_END
           && parts[first].kind != LINT_LAST_LINE)
    {
        first++;
    }
    if (first >= outline->count) {
        return false;
    }

    /* What a call takes is not known at first.  This ends, as each time some
     * group takes more, and none takes more than LINT_ENOUGH. */
    S_lint_find_targets(pRExC_state);
    while (S_lint_measure_widths(outline)) { }

    for (U32 id = 1; id < outline->count; id++) {
        struct lint_part * const part = &parts[id];
        struct lint_part * const parent = &parts[part->parent];

        if (parent->kind == LINT_ARM) {
            part->before = parent->before;
            part->behind = S_lint_with_rest(part->rest, parent->behind);
            parent->before = S_lint_with_rest(part->left, parent->before);
        }
        else if (   part->kind != LINT_ARM || parent->kind == LINT_LOOK
                 || parent->kind == LINT_DEFINE || parent->is_called)
        {
            part->before = part->behind = 0;
        }
        else {
            part->before = parent->before;
            part->behind = parent->behind;
        }

        /* A line feed can be behind a $, and a character is 3 */
        if (   (part->kind == LINT_START && part->before > 0)
            || (part->kind == LINT_END && part->behind > 0)
            || (part->kind == LINT_LAST_LINE && part->behind > 3))
        {
            FAIL_lint(RExC_start + (part->quantified ? part->anchor : part->end),
                      "Anchor cannot match here");
            return true;
        }
    }
    return false;
}

/* A single group sets the anchor apart even with written empties beside it. */
static bool
S_lint_grouped_arm(const struct lint_part *parts, const struct lint_part *arm)
{
    const struct lint_part *group = NULL;
    for (const struct lint_part *part = arm + 1;
         part < &parts[arm->after]; part = &parts[part->after])
    {
        if (part->vanishes)
            continue;
        if (group || part->quantified || !inRANGE(part->kind, LINT_GROUP, LINT_RUN))
            return false;
        group = part;
    }
    return group != NULL;
}

/* The whole pattern has been read, and nothing is wrong with it.  Under 'use re
 * "lint"' look for what is likely to be a slip, and refuse the pattern for the
 * first that is found. */
static void
S_check_outline(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_CHECK_OUTLINE;

    if (! LINT_NOTES || ! pRExC_state->outline) {
        return;
    }

    struct lint_outline * const outline = pRExC_state->outline;
    struct lint_part * const root = outline->parts;
    root->after = outline->count;

    S_lint_measure(outline);

    for (U32 id = 1; id < outline->count; id++) {
        if (root[id].idle) {
            FAIL_lint(RExC_start + root[id].end,
                      "Quantifier makes a zero-length expression optional");
            return;
        }
    }

    S_lint_same_alternative(aTHX_ pRExC_state);
    if (! RExC_lint) {
        return;
    }

    if (S_lint_check_anchors(aTHX_ pRExC_state)) {
        return;
    }

    /* A group can be matched elsewhere than where it stands if there are calls
     * or code, and a verb can end the match or the attempt */
    if (! root->calm) {
        return;
    }

    root->is_last = root->after_empty = true;
    for (U32 id = 1; id < outline->count; id++) {
        struct lint_part * const part = &root[id];
        S_lint_place(part, &root[part->parent]);
        if (   ! part->elsewhere
            && part->suffix == '?' && part->is_last && part->max > part->min
            && ! (part->after_empty && (part->min == 0 || part->body_empty)))
        {
            FAIL_lint(RExC_start + part->end,
                      "Lazy quantifier with nothing behind it takes no more"
                      " than its minimum");
            return;
        }

        if (part->kind == LINT_REF && S_lint_is_dead_reference(pRExC_state, id))
        {
            FAIL_lint(RExC_start + (part->quantified ? part->anchor : part->end),
                      "Reference to a group that cannot have matched");
            return;
        }
    }

    if (root->first != LINT_UNKNOWN && root->offers_text) {
        FAIL_lint(RExC_end, "The first match of the pattern is always empty");
        return;
    }

    /* Two alternatives or more */
    const struct lint_part * const first = &root[1];
    if (first->after == root->after) {
        return;
    }

    /* As one group, the alternative with the anchor shows that it is meant so,
     * and one that takes no text, as in ^$|a, can only be meant */
    const struct lint_part *last = first;
    bool others_open = false;
    bool others_close = false;
    for (const struct lint_part *arm = first; ; arm = &root[arm->after]) {
        last = arm;
        if (arm != first) {
            others_open = others_open || arm->some_open;
        }
        if (arm->after == root->after) {
            break;
        }
        others_close = others_close || arm->some_close;
    }

    if (first->all_open && ! others_open && ! first->zero_width
        && !S_lint_grouped_arm(root, first))
    {
        FAIL_lint(RExC_start + first->end,
                  "Only the first alternative is anchored to the start");
    }
    else if (   last->all_close && ! others_close && ! last->zero_width
             && !S_lint_grouped_arm(root, last))
    {
        FAIL_lint(RExC_start + last->end,
                  "Only the last alternative is anchored to the end");
    }
}
