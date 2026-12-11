#!/bin/bash
# Re-run only the admin user step, for a quick retry inside a running service.
# usage: bash fix-admin.sh
set -u
ADMIN_PASS="${ADMIN_PASS:-YnhTest-2026-Render!x}"
echo "users now:"; yunohost user list 2>&1 | head -20
yunohost user create admin -f "Render Admin" -p "$ADMIN_PASS" 2>&1 | tail -20
echo "users after:"; yunohost user list 2>&1 | head -20
