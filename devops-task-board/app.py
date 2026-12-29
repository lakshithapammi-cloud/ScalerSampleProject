"""DevOps Task Board - task storage backed by RDS PostgreSQL.

Connection settings come from environment variables:

  DB_HOST, DB_PORT, DB_NAME, DB_SSLMODE   - non-sensitive (ConfigMap)
  DB_USER, DB_PASSWORD                    - sensitive (Secret)

The application starts even if the database is unreachable: it keeps
serving /healthcheck, reports not-ready on /readyz and retries the
connection in the background until the database is back.
"""

import json
import logging
import os
import sys
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

import psycopg
from psycopg.errors import OperationalError
from psycopg_pool import ConnectionPool, PoolTimeout

logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s %(levelname)s %(message)s',
    stream=sys.stdout
)

logger = logging.getLogger('devops-task-board')

ROOT = Path(__file__).resolve().parent

DB_CONFIG = {
    'host': os.environ.get('DB_HOST', ''),
    'port': os.environ.get('DB_PORT', '5432'),
    'dbname': os.environ.get('DB_NAME', 'taskboard'),
    'sslmode': os.environ.get('DB_SSLMODE', 'require'),
    'user': os.environ.get('DB_USER', ''),
    'password': os.environ.get('DB_PASSWORD', ''),
}

POOL = None

# Safe to run several times in a row and from several pods at once:
# IF NOT EXISTS makes repeated runs a no-op and nothing is ever dropped.
CREATE_TASKS_TABLE = """
CREATE TABLE IF NOT EXISTS tasks (
    id    SERIAL PRIMARY KEY,
    title VARCHAR(120) NOT NULL,
    done  BOOLEAN NOT NULL DEFAULT FALSE
)
"""


def redact(text):
    """Return a log-safe version of a message (never expose the password)."""
    secret = DB_CONFIG.get('password') or ''
    if secret:
        text = text.replace(secret, '***')
    return text


def log_db_error(exc):
    logger.error('Database error (%s): %s', type(exc).__name__, redact(str(exc)))


def database_ready():
    """Cheap live check used by /readyz."""
    if POOL is None:
        return False
    try:
        with POOL.connection(timeout=3) as conn:
            conn.execute('SELECT 1')
        return True
    except Exception as exc:
        log_db_error(exc)
        return False


def init_database():
    """Create the tasks table, retrying forever until the DB is reachable."""
    while True:
        try:
            with POOL.connection(timeout=5) as conn:
                conn.execute(CREATE_TASKS_TABLE)
            logger.info('Database connection established, tasks table ready')
            return
        except Exception as exc:
            log_db_error(exc)
            logger.warning('Database unreachable, retrying in 5 seconds')
            time.sleep(5)


def fetch_tasks():
    with POOL.connection(timeout=3) as conn:
        rows = conn.execute(
            'SELECT id, title, done FROM tasks ORDER BY id'
        ).fetchall()
    return [{'id': r[0], 'title': r[1], 'done': r[2]} for r in rows]


def insert_task(title):
    with POOL.connection(timeout=3) as conn:
        row = conn.execute(
            'INSERT INTO tasks (title, done) VALUES (%s, %s) '
            'RETURNING id, title, done',
            (title, False),
        ).fetchone()
    return {'id': row[0], 'title': row[1], 'done': row[2]}


def update_task(task_id, done):
    with POOL.connection(timeout=3) as conn:
        row = conn.execute(
            'UPDATE tasks SET done = %s WHERE id = %s '
            'RETURNING id, title, done',
            (done, task_id),
        ).fetchone()
    if row is None:
        return None
    return {'id': row[0], 'title': row[1], 'done': row[2]}


def delete_task(task_id):
    with POOL.connection(timeout=3) as conn:
        row = conn.execute(
            'DELETE FROM tasks WHERE id = %s RETURNING id',
            (task_id,),
        ).fetchone()
    return row[0] if row is not None else None


class Handler(BaseHTTPRequestHandler):

    def log_message(self, fmt, *args):
        logger.info('%s %s', self.address_string(), fmt % args)

    def send_bytes(
        self,
        code,
        body,
        content_type='application/json; charset=utf-8'
    ):
        self.send_response(code)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.end_headers()
        self.wfile.write(body)

    def respond(self, code, obj):
        self.send_bytes(code, json.dumps(obj).encode('utf-8'))

    def read_json(self):
        try:
            size = int(self.headers.get('Content-Length', '0'))

            if not 0 < size <= 4096:
                return None

            obj = json.loads(self.rfile.read(size))

            return obj if isinstance(obj, dict) else None

        except (ValueError, json.JSONDecodeError):
            return None

    def do_GET(self):
        path = urlparse(self.path).path

        if path == '/healthcheck':
            # Deliberately independent of the database: a database
            # outage must not make Kubernetes restart healthy pods.
            return self.respond(
                200,
                {
                    'status': 'healthy',
                    'timestamp': datetime.now(timezone.utc).isoformat()
                }
            )

        if path == '/readyz':
            if not database_ready():
                return self.respond(
                    503,
                    {'status': 'not ready', 'database': 'unreachable'}
                )
            return self.respond(
                200,
                {
                    'status': 'ready',
                    'timestamp': datetime.now(timezone.utc).isoformat()
                }
            )

        if path == '/api/tasks':
            try:
                return self.respond(200, {'tasks': fetch_tasks()})
            except Exception as exc:
                log_db_error(exc)
                return self.respond(503, {'error': 'Database unavailable'})

        files = {
            '/': (
                'index.html',
                'text/html; charset=utf-8'
            ),
            '/static/styles.css': (
                'static/styles.css',
                'text/css; charset=utf-8'
            ),
            '/static/app.js': (
                'static/app.js',
                'application/javascript; charset=utf-8'
            ),
            '/static/images/logo.svg': (
                'static/images/logo.svg',
                'image/svg+xml'
            ),
            '/static/images/empty-state.svg': (
                'static/images/empty-state.svg',
                'image/svg+xml'
            )
        }

        if path not in files:
            return self.respond(404, {'error': 'Not found'})

        filename, content_type = files[path]

        return self.send_bytes(
            200,
            (ROOT / filename).read_bytes(),
            content_type
        )

    def do_POST(self):
        if urlparse(self.path).path != '/api/tasks':
            return self.respond(404, {'error': 'Not found'})

        obj = self.read_json()
        title = obj.get('title') if obj else None

        if (
            not isinstance(title, str)
            or not title.strip()
            or len(title.strip()) > 120
        ):
            return self.respond(
                400,
                {'error': 'Title must contain 1–120 characters'}
            )

        try:
            task = insert_task(title.strip())
        except Exception as exc:
            log_db_error(exc)
            return self.respond(503, {'error': 'Database unavailable'})

        logger.info('Created task id=%s', task['id'])

        return self.respond(201, task)

    def do_PATCH(self):
        path = urlparse(self.path).path

        if not path.startswith('/api/tasks/'):
            return self.respond(404, {'error': 'Not found'})

        try:
            task_id = int(path.rsplit('/', 1)[-1])
        except ValueError:
            return self.respond(404, {'error': 'Not found'})

        obj = self.read_json()

        if not obj or not isinstance(obj.get('done'), bool):
            return self.respond(
                400,
                {'error': 'done must be boolean'}
            )

        try:
            task = update_task(task_id, obj['done'])
        except Exception as exc:
            log_db_error(exc)
            return self.respond(503, {'error': 'Database unavailable'})

        if task is None:
            return self.respond(404, {'error': 'Task not found'})

        return self.respond(200, task)

    def do_DELETE(self):
        path = urlparse(self.path).path

        if not path.startswith('/api/tasks/'):
            return self.respond(404, {'error': 'Not found'})

        try:
            task_id = int(path.rsplit('/', 1)[-1])
        except ValueError:
            return self.respond(404, {'error': 'Not found'})

        try:
            deleted_id = delete_task(task_id)
        except Exception as exc:
            log_db_error(exc)
            return self.respond(503, {'error': 'Database unavailable'})

        if deleted_id is None:
            return self.respond(404, {'error': 'Task not found'})

        return self.respond(
            200,
            {'deleted': deleted_id}
        )


if __name__ == '__main__':
    port = int(os.environ.get('PORT', '8080'))

    server = ThreadingHTTPServer(
        ('0.0.0.0', port),
        Handler
    )

    logger.info(
        'DevOps Task Board listening on port %s',
        port
    )

    POOL = ConnectionPool(
        conninfo='',
        kwargs=DB_CONFIG,
        min_size=1,
        max_size=8,
        open=False,
    )

    # start=False + open(wait=False): the pool opens without blocking,
    # so the server starts even when the database is down.
    POOL.open(wait=False, timeout=5)

    # Table creation (and connection) keeps retrying in the background
    # until the database becomes reachable.
    threading.Thread(target=init_database, daemon=True).start()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        if POOL is not None:
            POOL.close()
        server.server_close()
