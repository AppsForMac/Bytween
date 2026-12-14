// OpenSSL 3 functions used by the in-memory TLS adapter on Linux.
// SSL owns both memory BIOs after SSL_set_bio. No socket or filesystem I/O.
import 'dart:ffi';

typedef Handle = Pointer<Void>;

class OpenSsl {
  OpenSsl(DynamicLibrary lib)
    : tlsMethod = lib.lookupFunction<Handle Function(), Handle Function()>(
        'TLS_method',
      ),
      sslCtxNew = lib
          .lookupFunction<Handle Function(Handle), Handle Function(Handle)>(
            'SSL_CTX_new',
          ),
      sslCtxFree = lib
          .lookupFunction<Void Function(Handle), void Function(Handle)>(
            'SSL_CTX_free',
          ),
      sslCtxCtrl = lib
          .lookupFunction<
            Long Function(Handle, Int32, Long, Handle),
            int Function(Handle, int, int, Handle)
          >('SSL_CTX_ctrl'),
      sslCtxSetOptions = lib
          .lookupFunction<
            Uint64 Function(Handle, Uint64),
            int Function(Handle, int)
          >('SSL_CTX_set_options'),
      sslCtxUseCertificate = lib
          .lookupFunction<
            Int32 Function(Handle, Handle),
            int Function(Handle, Handle)
          >('SSL_CTX_use_certificate'),
      sslCtxUsePrivatekey = lib
          .lookupFunction<
            Int32 Function(Handle, Handle),
            int Function(Handle, Handle)
          >('SSL_CTX_use_PrivateKey'),
      sslCtxCheckPrivateKey = lib
          .lookupFunction<Int32 Function(Handle), int Function(Handle)>(
            'SSL_CTX_check_private_key',
          ),
      sslNew = lib
          .lookupFunction<Handle Function(Handle), Handle Function(Handle)>(
            'SSL_new',
          ),
      sslFree = lib
          .lookupFunction<Void Function(Handle), void Function(Handle)>(
            'SSL_free',
          ),
      bioSMem = lib.lookupFunction<Handle Function(), Handle Function()>(
        'BIO_s_mem',
      ),
      bioNew = lib
          .lookupFunction<Handle Function(Handle), Handle Function(Handle)>(
            'BIO_new',
          ),
      bioFree = lib
          .lookupFunction<Int32 Function(Handle), int Function(Handle)>(
            'BIO_free',
          ),
      bioRead = lib
          .lookupFunction<
            Int32 Function(Handle, Handle, Int32),
            int Function(Handle, Handle, int)
          >('BIO_read'),
      bioWrite = lib
          .lookupFunction<
            Int32 Function(Handle, Handle, Int32),
            int Function(Handle, Handle, int)
          >('BIO_write'),
      bioCtrl = lib
          .lookupFunction<
            Long Function(Handle, Int32, Long, Handle),
            int Function(Handle, int, int, Handle)
          >('BIO_ctrl'),
      pemReadBioX509 = lib
          .lookupFunction<
            Handle Function(Handle, Handle, Handle, Handle),
            Handle Function(Handle, Handle, Handle, Handle)
          >('PEM_read_bio_X509'),
      pemReadBioPrivatekey = lib
          .lookupFunction<
            Handle Function(Handle, Handle, Handle, Handle),
            Handle Function(Handle, Handle, Handle, Handle)
          >('PEM_read_bio_PrivateKey'),
      x509Free = lib
          .lookupFunction<Void Function(Handle), void Function(Handle)>(
            'X509_free',
          ),
      evpPkeyFree = lib
          .lookupFunction<Void Function(Handle), void Function(Handle)>(
            'EVP_PKEY_free',
          ),
      sslSetBio = lib
          .lookupFunction<
            Void Function(Handle, Handle, Handle),
            void Function(Handle, Handle, Handle)
          >('SSL_set_bio'),
      sslSetAcceptState = lib
          .lookupFunction<Void Function(Handle), void Function(Handle)>(
            'SSL_set_accept_state',
          ),
      sslSetConnectState = lib
          .lookupFunction<Void Function(Handle), void Function(Handle)>(
            'SSL_set_connect_state',
          ),
      sslDoHandshake = lib
          .lookupFunction<Int32 Function(Handle), int Function(Handle)>(
            'SSL_do_handshake',
          ),
      sslGetError = lib
          .lookupFunction<
            Int32 Function(Handle, Int32),
            int Function(Handle, int)
          >('SSL_get_error'),
      errClearError = lib.lookupFunction<Void Function(), void Function()>(
        'ERR_clear_error',
      ),
      sslRead = lib
          .lookupFunction<
            Int32 Function(Handle, Handle, Int32),
            int Function(Handle, Handle, int)
          >('SSL_read'),
      sslWrite = lib
          .lookupFunction<
            Int32 Function(Handle, Handle, Int32),
            int Function(Handle, Handle, int)
          >('SSL_write'),
      sslShutdown = lib
          .lookupFunction<Int32 Function(Handle), int Function(Handle)>(
            'SSL_shutdown',
          ),
      sslGet0PeerCertificate = lib
          .lookupFunction<Handle Function(Handle), Handle Function(Handle)>(
            'SSL_get0_peer_certificate',
          ),
      i2dX509 = lib
          .lookupFunction<
            Int32 Function(Handle, Handle),
            int Function(Handle, Handle)
          >('i2d_X509');
  final Handle Function() tlsMethod;
  final Handle Function(Handle) sslCtxNew;
  final void Function(Handle) sslCtxFree;
  final int Function(Handle, int, int, Handle) sslCtxCtrl;
  final int Function(Handle, int) sslCtxSetOptions;
  final int Function(Handle, Handle) sslCtxUseCertificate;
  final int Function(Handle, Handle) sslCtxUsePrivatekey;
  final int Function(Handle) sslCtxCheckPrivateKey;
  final Handle Function(Handle) sslNew;
  final void Function(Handle) sslFree;
  final Handle Function() bioSMem;
  final Handle Function(Handle) bioNew;
  final int Function(Handle) bioFree;
  final int Function(Handle, Handle, int) bioRead;
  final int Function(Handle, Handle, int) bioWrite;
  final int Function(Handle, int, int, Handle) bioCtrl;
  final Handle Function(Handle, Handle, Handle, Handle) pemReadBioX509;
  final Handle Function(Handle, Handle, Handle, Handle) pemReadBioPrivatekey;
  final void Function(Handle) x509Free;
  final void Function(Handle) evpPkeyFree;
  final void Function(Handle, Handle, Handle) sslSetBio;
  final void Function(Handle) sslSetAcceptState;
  final void Function(Handle) sslSetConnectState;
  final int Function(Handle) sslDoHandshake;
  final int Function(Handle, int) sslGetError;
  final void Function() errClearError;
  final int Function(Handle, Handle, int) sslRead;
  final int Function(Handle, Handle, int) sslWrite;
  final int Function(Handle) sslShutdown;
  final Handle Function(Handle) sslGet0PeerCertificate;
  final int Function(Handle, Handle) i2dX509;
}
