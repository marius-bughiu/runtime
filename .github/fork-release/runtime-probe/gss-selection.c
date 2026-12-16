/* Capture only the GSS mechanism set. The test never accesses a credential store. */
#include <stdint.h>
#include <assert.h>
#include <string.h>
#include <gssapi/gssapi.h>
#include <gssapi/gssapi_krb5.h>
#include "pal_gssapi.h"

static int expected_package;
static int calls;

OM_uint32 __wrap_gss_acquire_cred(OM_uint32* minor, gss_name_t name, OM_uint32 lifetime,
                                 gss_OID_set mechanisms, gss_cred_usage_t usage,
                                 gss_cred_id_t* cred, gss_OID_set* actual, OM_uint32* expiry)
{
    static const unsigned char ntlm[] = {0x2b,0x06,0x01,0x04,0x01,0x82,0x37,0x02,0x02,0x0a};
    assert(name == GSS_C_NO_NAME && usage == GSS_C_ACCEPT && lifetime == GSS_C_INDEFINITE);
    assert(actual == NULL && expiry == NULL);
    if (expected_package == PAL_GSS_NEGOTIATE)
        assert(mechanisms == GSS_C_NO_OID_SET);
    else
    {
        assert(mechanisms && mechanisms->count == 1);
        gss_OID oid = mechanisms->elements;
        if (expected_package == PAL_GSS_KERBEROS)
            assert(oid->length == gss_mech_krb5->length && memcmp(oid->elements, gss_mech_krb5->elements, oid->length) == 0);
        else
            assert(oid->length == sizeof(ntlm) && memcmp(oid->elements, ntlm, sizeof(ntlm)) == 0);
    }
    calls++;
    *minor = 0;
    *cred = GSS_C_NO_CREDENTIAL;
    return GSS_S_COMPLETE;
}

int main(void)
{
    const int packages[] = {PAL_GSS_NEGOTIATE, PAL_GSS_KERBEROS, PAL_GSS_NTLM};
    for (unsigned i = 0; i < sizeof(packages)/sizeof(packages[0]); ++i)
    {
        expected_package = packages[i];
        uint32_t minor = 1;
        GssCredId* cred = NULL;
        assert(NetSecurityNative_AcquireAcceptorCred(&minor, expected_package, &cred) == GSS_S_COMPLETE);
        assert(minor == 0 && cred == NULL);
    }
    assert(calls == 3);
}
