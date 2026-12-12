<?php
// Keep the wiki settings in the database, so a new container finds them.
// Use: php wiki-config.php get > LocalSettings.php
//      php wiki-config.php save < LocalSettings.php
$url = getenv('DATABASE_URL');
if (!$url) {
    fwrite(STDERR, "DATABASE_URL is not set\n");
    exit(2);
}
$u = parse_url($url);
$host = $u['host'] ?? '';
$port = $u['port'] ?? 5432;
$db = ltrim($u['path'] ?? '', '/');
$user = urldecode($u['user'] ?? '');
$pass = urldecode($u['pass'] ?? '');
if ($host === '' || $db === '') {
    fwrite(STDERR, "DATABASE_URL is not complete\n");
    exit(2);
}
$conn = 'host=' . $host . ' port=' . $port . ' dbname=' . $db
    . ' user=' . $user . ' password=' . $pass . ' sslmode=require connect_timeout=10';
$c = @pg_connect($conn);
if (!$c) {
    fwrite(STDERR, "cannot connect to the database\n");
    exit(3);
}
@pg_query($c, 'CREATE TABLE IF NOT EXISTS wiki_config (conf text)');
$cmd = $argv[1] ?? 'get';
if ($cmd === 'get') {
    $r = @pg_query($c, 'SELECT conf FROM wiki_config LIMIT 1');
    if (!$r || pg_num_rows($r) === 0) {
        exit(1);
    }
    echo pg_fetch_result($r, 0, 0);
    exit(0);
}
if ($cmd === 'save') {
    $conf = stream_get_contents(STDIN);
    if ($conf === false || trim($conf) === '') {
        exit(4);
    }
    @pg_query($c, 'DELETE FROM wiki_config');
    $r = @pg_query($c, "INSERT INTO wiki_config (conf) VALUES ('" . pg_escape_string($c, $conf) . "')");
    exit($r ? 0 : 5);
}
fwrite(STDERR, "unknown command\n");
exit(6);
