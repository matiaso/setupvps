<?php
// The login form offers only this server's MariaDB, so Adminer can't be used to reach other hosts.
require_once '/var/www/html/plugins/login-servers.php';
return new AdminerLoginServers(array('mariadb' => array('server' => 'mariadb', 'driver' => 'server')));
