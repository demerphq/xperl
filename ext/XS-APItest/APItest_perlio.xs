void
perlio_noclone(InputStream stream)
    CODE:
        if (!PerlIO_push(aTHX_ stream, (PerlIO_funcs *)&APItest_noclone, "r", NULL))
            croak("Cannot push the noncloning layer");

void
perlio_nbio_position_transport(InputStream stream)
    CODE:
        while (PerlIOValid(PerlIONext(stream)))
            PerlIO_pop(aTHX_ stream);
        APItest_position_transport = PerlIO_unix;
        APItest_position_transport.name = "APItest_position_transport";
        APItest_position_transport.Seek = APItest_position_seek;
        APItest_position_transport.Tell = APItest_position_tell;
        PerlIOBase(stream)->tab = &APItest_position_transport;
        APItest_position = 0;
        APItest_position_mode = 0;
        PerlIO_define_nbio_transport(&APItest_position_transport,
            APItest_position_query, APItest_transport_wait);

void
perlio_nbio_position_mode(int mode)
    CODE:
        APItest_position_mode = mode;

SV *
perlio_nbio_seek(InputStream stream, IV offset, int whence)
    CODE:
    {
        PerlIO_nbio_result result;
        int status = PerlIO_nbio_seek(stream, (Off_t)offset, whence, &result);
        RETVAL = APItest_nbio_result(aTHX_ status, &result, NULL);
    }
    OUTPUT:
        RETVAL

SV *
perlio_nbio_tell(InputStream stream)
    CODE:
    {
        PerlIO_nbio_result result;
        Off_t position = -123;
        int status = PerlIO_nbio_tell(stream, &position, &result);
        RETVAL = APItest_nbio_result(aTHX_ status, &result, NULL);
        (void)hv_stores((HV *)SvRV(RETVAL), "position", newSViv((IV)position));
    }
    OUTPUT:
        RETVAL

void
perlio_nbio_passthrough(InputStream stream)
    CODE:
        if (!PerlIO_push(aTHX_ stream, &APItest_nbio_passthrough,
                (PerlIOBase(stream)->flags & PERLIO_F_CANWRITE) ? "w" : "r", NULL))
            croak("Cannot push the passthrough test layer");

void
perlio_nbio_register(bool enabled)
    CODE:
        Perl_PerlIO_define_nbio_layer(aTHX_ &APItest_nbio_passthrough,
            enabled ? APItest_nbio_query : APItest_nbio_unsupported);

void
perlio_nbio_transport(InputStream stream, int registration = 1)
    CODE:
        if (!APItest_nbio_transport.fsize) {
            APItest_nbio_transport = PerlIO_unix;
            APItest_nbio_transport.name = "APItest_nbio_transport";
            APItest_nbio_transport.Fileno = APItest_transport_fileno;
            APItest_nbio_transport.Read = APItest_transport_read;
        }
        while (PerlIOValid(PerlIONext(stream)))
            stream = PerlIONext(stream);
        if (PerlIOBase(stream)->tab != &PerlIO_unix
            && PerlIOBase(stream)->tab != &APItest_nbio_transport)
            croak("Expected a unix test transport");
        PerlIOBase(stream)->tab = (PerlIO_funcs *)&APItest_nbio_transport;
        if (registration > 0)
            Perl_PerlIO_define_nbio_transport(aTHX_ &APItest_nbio_transport,
                APItest_nbio_query, APItest_transport_wait);
        else if (registration == 0)
            Perl_PerlIO_define_nbio_layer(aTHX_ &APItest_nbio_transport, APItest_nbio_query);

void
perlio_nbio_transport_targets(int current = -1, int after_read = -1)
    CODE:
        APItest_transport_target = current;
        APItest_transport_after_read = after_read;

void
perlio_nbio_builtin_transport()
    CODE:
        Perl_PerlIO_define_nbio_transport(aTHX_ &PerlIO_unix,
            APItest_nbio_query, APItest_transport_wait);

void
perlio_nbio_error_layer(InputStream stream)
    CODE:
        Perl_PerlIO_define_nbio_layer(aTHX_ &APItest_nbio_error, APItest_nbio_query);
        if (!PerlIO_push(aTHX_ stream, &APItest_nbio_error, "r", NULL))
            croak("Cannot push the error test layer");

void
perlio_define_push_read_layer()
    CODE:
        PerlIO_define_layer(aTHX_ &APItest_push_read);

void
perlio_nbio_text_layer(InputStream stream, bool short_reads = FALSE)
    CODE:
    {
        const PerlIO_funcs *table = short_reads ? &APItest_nbio_short_text
                                                : &APItest_nbio_passthrough;
        if (!PerlIO_push(aTHX_ stream, table, "r", NULL))
            croak("Cannot push the text test layer");
        PerlIOBase(stream)->flags |= PERLIO_F_UTF8;
        Perl_PerlIO_define_nbio_layer(aTHX_ table, APItest_nbio_text_query);
    }

SV *
perlio_duplex(InputStream source)
    CODE:
    {
        int fd = PerlLIO_dup(PerlIO_fileno(source));
        PerlIO *stream;
        GV *handle;
        IO *io;
        if (fd < 0)
            croak("Cannot duplicate the test descriptor");
        stream = PerlIO_fdopen(fd, "r+");
        if (!stream) {
            PerlLIO_close(fd);
            croak("Cannot create a duplex test stream");
        }
        handle = (GV *)sv_newmortal();
        gv_init_pvn(handle, gv_stashpvs("IO::Handle", GV_ADD), "__ANONIO__", 10, 0);
        io = GvIOn(handle);
        IoIFP(io) = stream;
        IoOFP(io) = stream;
        IoTYPE(io) = IoTYPE_RDWR;
        RETVAL = newRV_inc((SV *)handle);
        sv_bless(RETVAL, gv_stashpvs("IO::Handle", GV_ADD));
    }
    OUTPUT:
        RETVAL

void
perlio_legacy_layer(InputStream stream)
    CODE:
        if (!APItest_push_legacy(aTHX_ stream))
            croak("Cannot push the legacy test layer");

UV
perlio_nbio_capabilities(InputStream stream)
    CODE:
        RETVAL = PerlIO_nbio_capabilities(stream);
    OUTPUT:
        RETVAL

SV *
perlio_nbio_read_sv(InputStream stream, UV limit, SV *target = NULL)
    CODE:
    {
        PerlIO_nbio_result result;
        SV *buffer = target ? target : sv_2mortal(newSV(0));
        int status = PerlIO_nbio_read_sv(stream, buffer, limit, &result);
        RETVAL = APItest_nbio_result(aTHX_ status, &result, buffer);
    }
    OUTPUT:
        RETVAL

SV *
perlio_nbio_read(InputStream stream, UV limit)
    CODE:
    {
        PerlIO_nbio_result result;
        int status;
        SV *buffer;
        if (limit > PERLIO_NBIO_MAX)
            limit = PERLIO_NBIO_MAX;
        buffer = sv_2mortal(newSV(limit + 1));
        SvPOK_on(buffer);
        status = PerlIO_nbio_read(stream, SvPVX(buffer), limit, &result);
        SvCUR_set(buffer, result.transferred);
        *SvEND(buffer) = '\0';
        RETVAL = APItest_nbio_result(aTHX_ status, &result, buffer);
    }
    OUTPUT:
        RETVAL

SV *
perlio_nbio_write(OutputStream stream, SV *buffer, UV offset = 0)
    CODE:
    {
        STRLEN length;
        const char *bytes = SvPVbyte(buffer, length);
        PerlIO_nbio_result result;
        int status;
        if (offset > length)
            croak("Offset exceeds buffer length");
        status = PerlIO_nbio_write(stream, bytes + offset, length - offset,
                                  &result);
        RETVAL = APItest_nbio_result(aTHX_ status, &result, NULL);
    }
    OUTPUT:
        RETVAL

SV *
perlio_nbio_finish(OutputStream stream)
    CODE:
    {
        PerlIO_nbio_result result;
        int status = PerlIO_nbio_finish(stream, &result);
        RETVAL = APItest_nbio_result(aTHX_ status, &result, NULL);
    }
    OUTPUT:
        RETVAL

SV *
perlio_nbio_flush(OutputStream stream)
    CODE:
    {
        PerlIO_nbio_result result;
        int status = PerlIO_nbio_flush(stream, &result);
        RETVAL = APItest_nbio_result(aTHX_ status, &result, NULL);
    }
    OUTPUT:
        RETVAL

SV *
perlio_flush_test(int failure, bool encoded = FALSE, bool recursive = FALSE, bool stacked = FALSE, bool crlf = FALSE)
    CODE:
#ifdef USE_PERLIO
        RETVAL = APItest_perlio_flush_test(aTHX_ failure, encoded, recursive,
                                         stacked, crlf);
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
