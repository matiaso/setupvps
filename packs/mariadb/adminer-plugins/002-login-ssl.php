<?php
// MariaDB requires TLS on every network connection. "verify" => true makes Adminer pass
// MYSQLI_CLIENT_SSL; with "verify" => false it passes only MYSQLI_CLIENT_SSL_DONT_VERIFY_SERVER_CERT,
// which PHP's mysqlnd treats as "no TLS" (the connection is then refused). Without a "ca" mysqlnd
// encrypts but doesn't check the certificate, which suits the internal host name "mariadb" (the
// certificate is for db.<domain>).
require_once '/var/www/html/plugins/login-ssl.php';
return new AdminerLoginSsl(array('verify' => true));
