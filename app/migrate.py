"""Apply the SQLAlchemy schema using the isolated database admin login."""

import os
from urllib.parse import quote

from sqlalchemy import bindparam, create_engine, text

from .db import Base


def connection_url(url_variable: str, password_file_variable: str) -> str:
    url = os.environ[url_variable]
    with open(os.environ[password_file_variable], encoding="utf-8") as stream:
        password = stream.read().strip()
    if "${DB_PASSWORD}" not in url:
        raise SystemExit(f"{url_variable} must contain the password placeholder")
    return url.replace("${DB_PASSWORD}", quote(password, safe=""))


def main() -> None:
    admin_engine = create_engine(connection_url("DB_ADMIN_URL", "DB_ADMIN_PASSWORD_FILE"), pool_pre_ping=True)
    app_engine = create_engine(connection_url("DB_APP_URL", "DB_APP_PASSWORD_FILE"), pool_pre_ping=True)
    try:
        Base.metadata.create_all(admin_engine)
        managed_tables = sorted(Base.metadata.tables)
        if not managed_tables:
            raise RuntimeError("Application metadata contains no managed tables")
        with admin_engine.connect() as connection:
            objects = connection.execute(
                text(
                    "SELECT c.relname, pg_get_userbyid(c.relowner), c.relkind "
                    "FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
                    "WHERE n.nspname = 'public' AND ("
                    "(c.relkind IN ('r', 'p') AND c.relname IN :managed_tables) OR "
                    "(c.relkind = 'S' AND EXISTS ("
                    "SELECT 1 FROM pg_depend d "
                    "JOIN pg_class parent ON parent.oid = d.refobjid "
                    "JOIN pg_namespace parent_ns ON parent_ns.oid = parent.relnamespace "
                    "WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid "
                    "AND d.refclassid = 'pg_class'::regclass AND d.deptype IN ('a', 'i') "
                    "AND parent_ns.nspname = 'public' AND parent.relname IN :managed_tables"
                    "))"
                    ")"
                ).bindparams(bindparam("managed_tables", expanding=True)),
                {"managed_tables": managed_tables},
            ).all()

        admin_tables = [row[0] for row in objects if row[1] == "admin" and row[2] in ("r", "p")]
        app_tables = [row[0] for row in objects if row[1] == "app_rw" and row[2] in ("r", "p")]
        admin_sequences = [row[0] for row in objects if row[1] == "admin" and row[2] == "S"]
        app_sequences = [row[0] for row in objects if row[1] == "app_rw" and row[2] == "S"]
        unexpected_owners = [row[0] for row in objects if row[1] not in ("admin", "app_rw")]
        if unexpected_owners:
            raise RuntimeError("Public schema contains objects owned by an unsupported role")

        quote_admin = admin_engine.dialect.identifier_preparer.quote
        quote_app = app_engine.dialect.identifier_preparer.quote
        with admin_engine.begin() as connection:
            connection.exec_driver_sql("GRANT USAGE ON SCHEMA public TO app_rw, app_ro")
            for table in sorted(admin_tables):
                name = quote_admin(table)
                connection.exec_driver_sql(f"GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.{name} TO app_rw")
                connection.exec_driver_sql(f"GRANT SELECT ON TABLE public.{name} TO app_ro")
            for sequence in sorted(admin_sequences):
                name = quote_admin(sequence)
                connection.exec_driver_sql(f"GRANT USAGE, SELECT ON SEQUENCE public.{name} TO app_rw")
            connection.exec_driver_sql(
                "ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public "
                "GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw"
            )
            connection.exec_driver_sql(
                "ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public GRANT SELECT ON TABLES TO app_ro"
            )
            connection.exec_driver_sql(
                "ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO app_rw"
            )

        # Before this migration was introduced, the app may have created tables
        # as app_rw. That owner can safely grant read-only access to app_ro.
        with app_engine.begin() as connection:
            for table in sorted(app_tables):
                name = quote_app(table)
                connection.exec_driver_sql(f"GRANT SELECT ON TABLE public.{name} TO app_ro")
            for sequence in sorted(app_sequences):
                name = quote_app(sequence)
                connection.exec_driver_sql(f"GRANT USAGE, SELECT ON SEQUENCE public.{name} TO app_rw")
        print(f"schema_migration=complete tables={len(admin_tables) + len(app_tables)}")
    finally:
        admin_engine.dispose()
        app_engine.dispose()


if __name__ == "__main__":
    main()

