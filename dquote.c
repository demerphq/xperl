/*    dquote.c
 *
 * This file contains functions that are related to
 * parsing double-quotish expressions.
 *
*/

/*
 *      Double, double toil and trouble;
 *      Fire burn and cauldron bubble.
 *              --The Weird Sisters
 *
 *     [Act IV, scene i of _Macbeth_]
 */

#include "EXTERN.h"
#define PERL_IN_DQUOTE_C
#include "perl.h"

/* XXX Add documentation after final interface and behavior is decided */

bool
Perl_grok_bslash_c(pTHX_ const char   source,
                         U8 *         result,
                         const char** message,
                         U32 *        packed_warn)
{
    PERL_ARGS_ASSERT_GROK_BSLASH_C;

    /* This returns TRUE if the \c? sequence is valid; FALSE otherwise.  If it
     * is valid, the sequence evaluates to a single character, which will be
     * stored into *result.
     *
     * source   is the character immediately after a '\c' sequence.
     * result   points to a char variable into which this function will store
     *          what the sequence evaluates to, if valid; unchanged otherwise.
     * message  A pointer to any warning or error message will be stored into
     *          this pointer; NULL if none.
     * packed_warn if NULL on input asks that this routine display any warning
     *          messages.  Otherwise, if the function found a warning, the
     *          packed warning categories will be stored into *packed_warn (and
     *          the corresponding message text into *message); 0 if none.
     */

    *message = NULL;
    if (packed_warn) *packed_warn = 0;

    if (! isPRINT_A(source)) {
        *message = "Character following \"\\c\" must be printable ASCII";
        return FALSE;
    }

    if (source == '{') {
        const char control = toCTRL('{');
        if (isPRINT_A(control)) {
            /* diag_listed_as: Use "%s" instead of "%s" */
            *message = form(PERL_DIAG_DIE_SYNTAX("Use \"%c\" instead of \"\\c{\""), control);
        }
        else {
            *message = "Sequence \"\\c{\" invalid";
        }
        return FALSE;
    }

    *result = toCTRL(source);
    if (isPRINT_A(*result) && ckWARN(WARN_SYNTAX)) {
        const char * const warning = form_clearer_control_msg(source, *result);

        if (packed_warn) {
            *message = warning;
            *packed_warn = packWARN(WARN_SYNTAX);
        }
        else {
            warner(packWARN(WARN_SYNTAX), "%s", warning);
        }
    }

    return TRUE;
}

const char *
Perl_form_clearer_control_msg(pTHX_
        const char source,        /* The character after '\c' */
        const U8 result)          /* The printable one that this gives */
{
    PERL_ARGS_ASSERT_FORM_CLEARER_CONTROL_MSG;

    /* Return the text of the message about a '\c' that is not for a control
     * character */

    U8 clearer[3];
    U8 i = 0;

    if (! isWORDCHAR(result)) {
        clearer[i++] = '\\';
    }
    clearer[i++] = result;
    clearer[i++] = '\0';

    return form(PERL_DIAG_WARN_SYNTAX("\"\\c%c\" is more clearly written simply as \"%s\""),
                source, clearer);
}

const char *
Perl_form_alien_digit_msg(pTHX_
        const U8 which,           /* 8 or 16 */
        const STRLEN valids_len,  /* length of input before first bad char */
        const char * const first_bad, /* Ptr to that bad char */
        const char * const send,      /* End of input string */
        const bool UTF,               /* Is it in UTF-8? */
        const bool braced)            /* Is it enclosed in {} */
{
    PERL_ARGS_ASSERT_FORM_ALIEN_DIGIT_MSG;

    /* Generate a mortal SV containing an appropriate warning message about
     * alien characters found in an octal or hex constant given by the inputs,
     * and return a pointer to that SV's string.  The message looks like:
     *
     * Non-hex character '?' terminates \x early.  Resolved as "\x{...}"
     *
     */

    /* The usual worst case scenario: 2 chars to display per byte, plus \x{}
     * (leading zeros could take up more space, and the scalar will
     * automatically grow if necessary).  Space for NUL is added by the newSV()
     * function */
    SV * display_char = newSV(2 * UTF8_MAXBYTES + 4);
    SV * message_sv = sv_newmortal();
    char symbol;

    assert(which == 8 || which == 16);

    /* Calculate the display form of the character */
    if (    UVCHR_IS_INVARIANT(*first_bad)
        || (UTF && isUTF8_CHAR((U8 *) first_bad, (U8 *) send)))
    {
        pv_uni_display(display_char, (U8 *) first_bad, UTF8SKIP(first_bad),
                                                    (STRLEN) -1, UNI_DISPLAY_QQ);
    }
    else {  /* Is not UTF-8, or is illegal UTF-8.  Show just the one byte */

        /* It also isn't a UTF-8 invariant character, so no display shortcuts
         * are available.  Use \\x{...} */
        sv_setpvf(display_char, "\\x{%02x}", *first_bad);
    }

    /* Ready to start building the message */
    sv_setpvs(message_sv, "Non-");
    if (which == 8) {
        sv_catpvs(message_sv, "octal");
        if (braced) {
            symbol = 'o';
        }
        else {
            symbol = '0';   /* \008, for example */
        }
    }
    else {
        sv_catpvs(message_sv, "hex");
        symbol = 'x';
    }
    sv_catpvs(message_sv, " character ");

    if (isPRINT(*first_bad)) {
        sv_catpvs(message_sv, "'");
    }
    sv_catsv(message_sv, display_char);
    if (isPRINT(*first_bad)) {
        sv_catpvs(message_sv, "'");
    }
    sv_catpvf(message_sv, " terminates \\%c early.  Resolved as "
                                     "\"\\%c", symbol, symbol);
    if (braced) {
        sv_catpvs(message_sv, "{");
    }

    /* Octal constants have an extra leading 0, but \0 already includes that */
    if (symbol == 'o' && valids_len < 3) {
        sv_catpvs(message_sv, "0");
    }
    if (valids_len == 0) {  /* No legal digits at all */
        sv_catpvs(message_sv, "00");
    }
    else if (valids_len == 1) { /* Just one is legal */
        sv_catpvs(message_sv, "0");
    }
    sv_catpvn(message_sv, first_bad - valids_len, valids_len);

    if (braced) {
        sv_catpvs(message_sv, "}");
    }
    else {
        sv_catsv(message_sv, display_char);
    }
    sv_catpvs(message_sv, "\"");

    SvREFCNT_dec_NN(display_char);

    return SvPVX_const(message_sv);
}

const char *
Perl_form_cp_too_large_msg(pTHX_
        const U8 which,        /* 8 or 16 */
        const char * string,   /* NULL, or the text that is supposed to
                                  represent a code point */
        const Size_t len,      /* length of 'string' if not NULL; else 0 */
        const UV cp)           /* 0 if 'string' not NULL; else the too-large
                                  code point */
{
    PERL_ARGS_ASSERT_FORM_CP_TOO_LARGE_MSG;

    /* Generate a mortal SV containing an appropriate warning message about
     * code points that are too large for this system, given by the inputs,
     * and return a pointer to that SV's string.  Either the text of the string
     * to be converted to a code point is input, or a code point itself.  The
     * former is needed to accurately represent something that overflows.
     *
     * The message looks like:
     *
     * Use of code point %s is not allowed; the permissible max is %s
     *
     */

    SV * message_sv = sv_newmortal();
    const char * format;
    const char * prefix;

    assert(which == 8 || which == 16);

    /* One but not both must be non-zero */
    assert((string != NULL) ^ (cp != 0));
    assert((string == NULL) || len);

    if (which == 8) {
        format = "%" UVof;
        prefix = "0";
    }
    else {
        format = "%" UVXf;
        prefix = "0x";
    }

    sv_setpvf(message_sv, "Use of code point %s", prefix);
    if (string) {
        sv_catpvf(message_sv, "%.*s", (int) len, string);
    }
    else {
        sv_catpvf(message_sv, format, cp);
    }
    sv_catpvf(message_sv, " is not allowed; the permissible max is %s", prefix);
    sv_catpvf(message_sv, format, MAX_LEGAL_CP);

    return SvPVX_const(message_sv);
}

static bool
S_get_braced_digits(pTHX_ char **s, const char * const e,
                          const U8 which,           /* 8 or 16 */
                          const char ** digits,
                          STRLEN * len,
                          const char ** message,
                          U32 * packed_warn,
                          const U8 strict,
                          const bool UTF)
{
    PERL_ARGS_ASSERT_GET_BRACED_DIGITS;

    /* Find the number in a \x{...} or \o{...} in a pattern.  *s to e is what
     * is between the braces, without the blanks next to them.
     *
     * In a pattern the braces must hold one number and nothing else.  If
     * there is any other character this returns FALSE, with an error in
     * *message and *s just past the character.  Underscores are not part of
     * the number, wherever they are, but as in a numeric literal there is a
     * warning about one that is not between two digits.  "use re 'strict'"
     * turns on the 'regexp' warnings, so for 'strict' it is in that category
     * as well.  If 'strict' is above 1 the message is not for a warning, so it
     * is set without a category.
     *
     * *digits and *len are set to text for grok_hex() or grok_oct().  *len is
     * 0 if there are no digits; an escape with only underscores is then
     * reported as empty, and not for its underscores.  *message and
     * *packed_warn are as in grok_bslash_x(). */

    const char * const start = *s;
    const char * p;
    STRLEN count = 0;
    bool misplaced = FALSE;

#define IS_BRACED_DIGIT(p)  (which == 8 ? isOCTAL(*(p)) : isXDIGIT(*(p)))

    assert(which == 8 || which == 16);

    for (p = start; p < e; p++) {
        if (IS_BRACED_DIGIT(p)) {
            count++;
        }
        else if (*p != '_') {
            *s = (char *) p + ((UTF) ? UTF8_SAFE_SKIP(p, e) : 1);
            *message = (which == 8) ? "Non-octal character"
                                    : "Non-hex character";
            return FALSE;
        }
        else if (   p == start
                 || p + 1 == e
                 || ! IS_BRACED_DIGIT(p - 1)
                 || ! IS_BRACED_DIGIT(p + 1))
        {
            misplaced = TRUE;
        }
    }

    if (count == 0) {
        *len = 0;
        return TRUE;
    }

    if (misplaced) {
        const char * const text = (which == 8) ? "Misplaced _ in \\o{}"
                                               : "Misplaced _ in \\x{}";


        /* The grok functions stop at such an underscore, so take them out */
        SV * const sv = sv_2mortal(newSV(count));
        char * d = SvPVX(sv);

        for (p = start; p < e; p++) {
            if (*p != '_') {
                *d++ = *p;
            }
        }
        *d = '\0';

        *digits = SvPVX_const(sv);
        *len = count;

        const U32 category = (strict)
                             ? packWARN2(WARN_DIGIT, WARN_REGEXP)
                             : packWARN(WARN_DIGIT);

        if (strict > 1) {
            assert(packed_warn);
            *message = text;    /* And *packed_warn is 0 */
        }
        else if (Perl_ckwarn(aTHX_ category)) {
            if (packed_warn) {
                *message = text;
                *packed_warn = category;
            }
            else {
                warner(category, "%s", text);
            }
        }
    }

#undef IS_BRACED_DIGIT

    return TRUE;
}

bool
Perl_grok_bslash_o(pTHX_ char **s, const char * const send, UV *uv,
                      const char** message,
                      U32 *      packed_warn,
                      const U8   strict,
                      const bool in_pattern,
                      const bool allow_UV_MAX,
                      const bool UTF)
{
    PERL_ARGS_ASSERT_GROK_BSLASH_O;

/*  Documentation to be supplied when interface nailed down finally
 *  This returns FALSE if there is an error the caller should probably die
 *  from; otherwise TRUE.
 *	s   is the address of a pointer to a string.  **s is 'o', and the
 *	    previous character was a backslash.  At exit, *s will be advanced
 *	    to the byte just after those absorbed by this function.  Hence the
 *	    caller can continue parsing from there.  In the case of an error
 *	    when this function returns FALSE, continuing to parse is not an
 *	    option, this routine has generally positioned *s to point just to
 *	    the right of the first bad spot, so that a message that has a "<--"
 *	    to mark the spot will be correctly positioned.
 *	send - 1  gives a limit in *s that this function is not permitted to
 *	    look beyond.  That is, the function may look at bytes only in the
 *	    range *s..send-1
 *	uv  points to a UV that will hold the output value, valid only if the
 *	    return from the function is TRUE; may be changed from the input
 *	    value even when FALSE is returned.
 *      message  A pointer to any warning or error message will be stored into
 *          this pointer; NULL if none.
 *      packed_warn if NULL on input asks that this routine display any warning
 *          messages.  Otherwise, if the function found a warning, the packed
 *          warning categories will be stored into *packed_warn (and the
 *          corresponding message text into *message); 0 if none.
 *	strict is 1 if a warning about underscores in a pattern should be given
 *	    also when only 'regexp' warnings are on, as they are under
 *	    "use re 'strict'".  It is 2 under "use re 'lint'", where they
 *	    are an error: then *message is set, and *packed_warn is 0
 *	in_pattern is true if the escape is in a regular expression pattern.
 *	    Then a character within the braces that is not an octal digit is
 *	    an error instead of a warning, and underscores are ignored
 *	    wherever they are.
 *      allow_UV_MAX is true if this shouldn't fail if the input code point is
 *          UV_MAX, which is normally illegal, reserved for internal use.
 *	UTF is true iff the string *s is encoded in UTF-8.
 */
    char * e;
    char * rbrace;
    const char * digits;
    STRLEN numbers_len;
    STRLEN trailing_blanks_len = 0;
    I32 flags = PERL_SCAN_ALLOW_UNDERSCORES
              | PERL_SCAN_DISALLOW_PREFIX
              | PERL_SCAN_SILENT_NON_PORTABLE
              | PERL_SCAN_SILENT_ILLDIGIT
              | PERL_SCAN_SILENT_OVERFLOW;

    assert(*(*s - 1) == '\\');
    assert(* *s       == 'o');

    *message = NULL;
    if (packed_warn) *packed_warn = 0;

    (*s)++;

    if (send <= *s || **s != '{') {
        *message = "Missing braces on \\o{}";
        return FALSE;
    }

    rbrace = (char *) memchr(*s, '}', send - *s);
    if (!rbrace) {
        (*s)++;  /* Move past the '{' */

        /* Position beyond the legal digits and blanks */
        while (*s < send && isBLANK(**s)) {
            (*s)++;
        }

        while (*s < send && isOCTAL(**s)) {
            (*s)++;
        }

        *message = "Missing right brace on \\o{}";
        return FALSE;
    }

    /* Point to expected first digit (could be first byte of utf8 sequence if
     * not a digit) */
    (*s)++;
    while (isBLANK(**s)) {
        (*s)++;
    }

    e = rbrace;
    while (*s < e && isBLANK(*(e - 1))) {
        e--;
    }

    digits = *s;
    numbers_len = e - *s;
    if (   in_pattern
        && ! get_braced_digits(s, e, 8, &digits, &numbers_len, message,
                               packed_warn, strict, UTF))
    {
        return FALSE;
    }

    if (numbers_len == 0) {
        *s = rbrace + 1;
        *message = "Empty \\o{}";
        return FALSE;
    }

    *uv = grok_oct(digits, &numbers_len, &flags, NULL);
    if (UNLIKELY(   (flags & PERL_SCAN_GREATER_THAN_UV_MAX)
                 || (! allow_UV_MAX && *uv == UV_MAX)))
    {
        *message = form_cp_too_large_msg(8, digits, numbers_len, 0);
        *s = rbrace + 1;
        return FALSE;
    }

    while (isBLANK(**s)) {
        trailing_blanks_len++;
        (*s)++;
    }

    /* Note that if has non-octal, will ignore everything starting with that up
     * to the '}'.  A pattern with one has been refused above. */
    if (   ! in_pattern
        && numbers_len + trailing_blanks_len != (STRLEN) (e - *s))
    {
        *s += numbers_len;
        if (ckWARN(WARN_DIGIT)) {
            const char * failure = form_alien_digit_msg(8, numbers_len, *s, send,
                                                                      UTF, TRUE);
            if (packed_warn) {
                *message = failure;
                *packed_warn = packWARN(WARN_DIGIT);
            }
            else {
                warner(packWARN(WARN_DIGIT), "%s", failure);
            }
        }
    }

    /* Return past the '}' */
    *s = rbrace + 1;

    return TRUE;
}

bool
Perl_grok_bslash_x(pTHX_ char ** s, const char * const send, UV *uv,
                      const char** message,
                      U32 *      packed_warn,
                      const U8   strict,
                      const bool in_pattern,
                      const bool allow_UV_MAX,
                      const bool UTF)
{
    PERL_ARGS_ASSERT_GROK_BSLASH_X;

/*  Documentation to be supplied when interface nailed down finally
 *  This returns FALSE if there is an error the caller should probably die
 *  from; otherwise TRUE.
 *  It guarantees that the returned codepoint, *uv, when expressed as
 *  utf8 bytes, would fit within the skipped "\x{...}" bytes.
 *
 *  On input:
 *	s   is the address of a pointer to a string.  **s is 'x', and the
 *	    previous character was a backslash.  At exit, *s will be advanced
 *	    to the byte just after those absorbed by this function.  Hence the
 *	    caller can continue parsing from there.  In the case of an error,
 *	    this routine has generally positioned *s to point just to the right
 *	    of the first bad spot, so that a message that has a "<--" to mark
 *	    the spot will be correctly positioned.
 *	send - 1  gives a limit in *s that this function is not permitted to
 *	    look beyond.  That is, the function may look at bytes only in the
 *	    range *s..send-1
 *	uv  points to a UV that will hold the output value, valid only if the
 *	    return from the function is TRUE; may be changed from the input
 *	    value even when FALSE is returned.
 *      message  A pointer to any warning or error message will be stored into
 *          this pointer; NULL if none.
 *      packed_warn if NULL on input asks that this routine display any warning
 *          messages.  Otherwise, if the function found a warning, the packed
 *          warning categories will be stored into *packed_warn (and the
 *          corresponding message text into *message); 0 if none.
 *	strict is true if an escape without a digit should cause this to fail
 *	    instead of warn.  A single digit draws a warning, even at the end of
 *	    the input.  If it is above 1, which is for "use re 'lint'", the
 *	    message about a single digit or an underscore has no category, since
 *	    the caller makes an error of it.  So has one about a third digit
 *	    without braces, which is silent otherwise.
 *	in_pattern is true if the escape is in a regular expression pattern.
 *	    Then a character within the braces that is not a hex digit is an
 *	    error instead of a warning, and underscores are ignored wherever
 *	    they are.
 *      allow_UV_MAX is true if this shouldn't fail if the input code point is
 *          UV_MAX, which is normally illegal, reserved for internal use.
 *	UTF is true iff the string *s is encoded in UTF-8.
 */

#ifdef PERL_STRICT_HEX_ESCAPES
    /* Built to refuse a \x with no digits, and anything but blanks and one
     * number in \x{...}.  This allows "\x7" and "\x4g", as 'strict' does. */
    const bool need_digits = TRUE;
#else
    const bool need_digits = strict;
#endif
    char* e;
    char * rbrace;
    const char * digits;
    STRLEN numbers_len;
    STRLEN trailing_blanks_len = 0;
    I32 flags = PERL_SCAN_DISALLOW_PREFIX
              | PERL_SCAN_SILENT_ILLDIGIT
              | PERL_SCAN_NOTIFY_ILLDIGIT
              | PERL_SCAN_SILENT_NON_PORTABLE
              | PERL_SCAN_SILENT_OVERFLOW;

    assert(*(*s - 1) == '\\');
    assert(* *s      == 'x');

    *message = NULL;
    if (packed_warn) *packed_warn = 0;

    (*s)++;

    if (send <= *s) {
        if (need_digits) {
            *message = "Empty \\x";
            return FALSE;
        }

        /* Sadly, to preserve backcompat, an empty \x at the end of string is
         * interpreted as a NUL */
        if (ckWARN(WARN_DIGIT)) {
            if (! packed_warn) {
                warner(packWARN(WARN_DIGIT),
                       "Empty \\x.  Resolved as \"\\x00\"");
            }
            else {
                *message = "Empty \\x.  Resolved as \"\\x00\"";
                *packed_warn = packWARN(WARN_DIGIT);
            }
        }
        *uv = 0;
        return TRUE;
    }

    if (**s != '{') {
        numbers_len = 2;

        *uv = grok_hex(*s, &numbers_len, &flags, NULL);
        *s += numbers_len;

        if (   strict > 1 && packed_warn
            && numbers_len == 2 && *s < send && isXDIGIT(**s))
        {
            *message = "Use \\x{...} for more than two hex characters";
            *packed_warn = 0;
        }
        if (numbers_len == 0 && need_digits) {
            *s += (UTF) ? UTF8_SAFE_SKIP(*s, send) : 1;
            *message = "Non-hex character";
            return FALSE;
        }
        if (   numbers_len < 2
            && (strict || (flags & PERL_SCAN_NOTIFY_ILLDIGIT)))
        {
            /* "use re 'strict'" turns on the 'regexp' warnings */
            const U32 category = (strict)
                                 ? packWARN2(WARN_DIGIT, WARN_REGEXP)
                                 : packWARN(WARN_DIGIT);

            if (strict > 1 || Perl_ckwarn(aTHX_ category)) {
                const char * const failure =
                    (*s < send)
                    ? form_alien_digit_msg(16, numbers_len, *s, send, UTF,
                                           FALSE)
                    : form("Only one digit after \\x.  Resolved as \"\\x0%c\"",
                           *(*s - 1));

                if (packed_warn) {
                    *message = failure;
                    *packed_warn = (strict > 1) ? 0 : category;
                }
                else {
                    warner(category, "%s", failure);
                }
            }
        }
        return TRUE;
    }

    rbrace = (char *) memchr(*s, '}', send - *s);
    if (!rbrace) {
        (*s)++;  /* Move past the '{' */

        /* Position beyond legal blanks and digits */
        while (*s < send && isBLANK(**s)) {
            (*s)++;
        }

        while (*s < send && isXDIGIT(**s)) {
            (*s)++;
        }

        *message = "Missing right brace on \\x{}";
        return FALSE;
    }

    (*s)++;    /* Point to expected first digit (could be first byte of utf8
                  sequence if not a digit) */
    while (isBLANK(**s)) {
        (*s)++;
    }

    e = rbrace;
    while (*s < e && isBLANK(*(e - 1))) {
        e--;
    }

    digits = *s;
    numbers_len = e - *s;
    if (   in_pattern
        && ! get_braced_digits(s, e, 16, &digits, &numbers_len, message,
                               packed_warn, strict, UTF))
    {
        return FALSE;
    }

    if (numbers_len == 0) {
        if (need_digits) {
            *s = rbrace + 1;
            *message = "Empty \\x{}";
            return FALSE;
        }
        if (ckWARN(WARN_DIGIT)) {
            if (! packed_warn) {
                warner(packWARN(WARN_DIGIT),
                       "Empty \\x{}.  Resolved as \"\\x{00}\"");
            }
            else {
                *message = "Empty \\x{}.  Resolved as \"\\x{00}\"";
                *packed_warn = packWARN(WARN_DIGIT);
            }
        }
        *s = rbrace + 1;
        *uv = 0;
        return TRUE;
    }

    flags |= PERL_SCAN_ALLOW_UNDERSCORES;

    *uv = grok_hex(digits, &numbers_len, &flags, NULL);
    if (UNLIKELY(   (flags & PERL_SCAN_GREATER_THAN_UV_MAX)
                 || (! allow_UV_MAX && *uv == UV_MAX)))
    {
        *message = form_cp_too_large_msg(16, digits, numbers_len, 0);
        *s = e + 1;
        return FALSE;
    }

    while (isBLANK(**s)) {
        trailing_blanks_len++;
        (*s)++;
    }

    /* A pattern with a non-hex character has been refused above */
    if (   ! in_pattern
        && numbers_len + trailing_blanks_len != (STRLEN) (e - *s))
    {
        *s += numbers_len;
        if (need_digits) {
            *s += (UTF) ? UTF8_SAFE_SKIP(*s, send) : 1;
            *message = "Non-hex character";
            return FALSE;
        }

        if (ckWARN(WARN_DIGIT)) {
            const char * failure = form_alien_digit_msg(16, numbers_len, *s,
                                                                send, UTF, TRUE);
            if (! packed_warn) {
                warner(packWARN(WARN_DIGIT), "%s", failure);
            }
            else {
                *message = failure;
                *packed_warn = packWARN(WARN_DIGIT);
            }
        }
    }

    /* Return past the '}' */
    *s = rbrace + 1;

    return TRUE;
}

/*
 *      Whereof one cannot speak, thereof one must be silent.
 *              --Ludwig Wittgenstein
 *
 *     [Proposition 7 of _Tractatus Logico-Philosophicus_]
 */

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
