SV *
perlio_flush_test(int failure, bool encoded = FALSE, bool recursive = FALSE, bool stacked = FALSE)
    CODE:
#ifdef USE_PERLIO
        RETVAL = APItest_perlio_flush_test(aTHX_ failure, encoded, recursive,
                                         stacked);
#else
        RETVAL = newSV(0);
#endif
    OUTPUT:
        RETVAL

void
perlio_read(InputStream stream, UV limit)
    PPCODE:
    {
        SV *buffer;
        SSize_t count;
        int saved_errno;

        if (!stream || limit > 1048576)
            croak("Expected an open stream and a limit of at most 1 MiB");
        buffer = sv_2mortal(newSV(limit + 1));
        SvPOK_on(buffer);
        SETERRNO(0, 0);
        count = PerlIO_read(stream, SvPVX(buffer), limit);
        saved_errno = errno;
        SvCUR_set(buffer, count > 0 ? count : 0);
        *SvEND(buffer) = '\0';

        EXTEND(SP, 5);
        PUSHs(sv_2mortal(newSViv(count)));
        PUSHs(buffer);
        PUSHs(sv_2mortal(newSViv(saved_errno)));
        PUSHs(sv_2mortal(newSViv(PerlIO_error(stream))));
        PUSHs(sv_2mortal(newSViv(PerlIO_eof(stream))));
    }

void
perlio_write(OutputStream stream, SV *buffer, UV offset = 0)
    PPCODE:
    {
        STRLEN length;
        const char *bytes = SvPVbyte(buffer, length);
        SSize_t count;
        int saved_errno;

        if (!stream)
            croak("Expected an open output stream");
        if (offset > length)
            croak("Offset exceeds buffer length");
        SETERRNO(0, 0);
        count = PerlIO_write(stream, bytes + offset, length - offset);
        saved_errno = errno;

        EXTEND(SP, 3);
        PUSHs(sv_2mortal(newSViv(count)));
        PUSHs(sv_2mortal(newSViv(saved_errno)));
        PUSHs(sv_2mortal(newSViv(PerlIO_error(stream))));
    }

void
perlio_flush(OutputStream stream)
    PPCODE:
    {
        IV result;
        int saved_errno;

        if (!stream)
            croak("Expected an open output stream");
        SETERRNO(0, 0);
        result = PerlIO_flush(stream);
        saved_errno = errno;

        EXTEND(SP, 3);
        PUSHs(sv_2mortal(newSViv(result)));
        PUSHs(sv_2mortal(newSViv(saved_errno)));
        PUSHs(sv_2mortal(newSViv(PerlIO_error(stream))));
    }
