#include "postgres.h"
#include "fmgr.h"
#include "commands/user.h"
#include "utils/errcodes.h"
#include <string.h>

PG_MODULE_MAGIC;

static check_password_hook_type previous_check_password_hook = NULL;

static void
m3_check_password(const char *username, const char *password,
                 const PasswordType password_type, Datum validuntil_time,
                 bool validuntil_null)
{
    if (previous_check_password_hook != NULL)
        previous_check_password_hook(username, password, password_type,
                                     validuntil_time, validuntil_null);

    /* Only plaintext values can be measured. Disallow pre-hashed values so a
     * privileged role cannot bypass the minimum length by supplying a hash. */
    if (password_type != PASSWORD_TYPE_PLAINTEXT)
        ereport(ERROR,
                (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
                 errmsg("M3 password policy requires a plaintext password of at least 15 characters")));
    if (strlen(password) < 15)
        ereport(ERROR,
                (errcode(ERRCODE_INVALID_PARAMETER_VALUE),
                 errmsg("password must contain at least 15 characters")));
}

void
_PG_init(void)
{
    previous_check_password_hook = check_password_hook;
    check_password_hook = m3_check_password;
}

void
_PG_fini(void)
{
    check_password_hook = previous_check_password_hook;
}
