# Virtualmin API plugins for Nginx

use strict;
use warnings;
no warnings 'uninitialized';

use Time::Local;
require 'virtualmin-nginx-lib.pl';
our (%text, %config, $module_name, %access);

# feature_name()
# Returns a short name for this feature
sub feature_name
{
return $text{'feat_name'};
}

# feature_losing(&domain)
# Returns a description of what will be deleted when this feature is removed
sub feature_losing
{
return $text{'feat_losing'};
}

# feature_disname(&domain)
# Returns a description of what will be turned off when this feature is disabled
sub feature_disname
{
return $text{'feat_disname'};
}

# feature_label(in-edit-form)
# Returns the name of this feature, as displayed on the domain creation and
# editing form
sub feature_label
{
my ($edit) = @_;
return $edit ? $text{'feat_label2'} : $text{'feat_label'};
}

sub feature_hlink
{
return "label";
}

# feature_check()
# Checks if Nginx is actually installed, returns an error if not
sub feature_check
{
# Is nginx installed?
if (!-r $config{'nginx_config'}) {
	return &text('feat_econfig', "<tt>$config{'nginx_config'}</tt>");
	}
elsif (!&has_command($config{'nginx_cmd'})) {
	return &text('feat_ecmd', "<tt>$config{'nginx_cmd'}</tt>");
	}

return undef;
}

# feature_depends(&domain)
# Nginx needs a Unix login for the domain
sub feature_depends
{
my ($d) = @_;
return $text{'feat_edepunix'} if (!$d->{'unix'} && !$d->{'parent'});
return $text{'feat_edepdir'} if (!$d->{'dir'} && !$d->{'alias'});
return $text{'feat_eapache'} if ($d->{'web'});
return undef;
}

# feature_clash(&domain, [field])
# Returns undef if there is no clash for this domain for this feature, or
# an error message if so
sub feature_clash
{
my ($d, $field) = @_;
if (!$field || $field eq 'dom') {
	my $s = &find_domain_server($d);
	return $text{'feat_clash'} if ($s);
	}
return undef;
}

# feature_suitable([&parentdom], [&aliasdom], [&subdom])
# Returns 1 if some feature can be used with the specified alias and
# parent domains
sub feature_suitable
{
my ($parentdom, $aliasdom, $subdom) = @_;
return $subdom ? 0 : 1;
}

# feature_import(domain-name, user-name, db-name)
# Returns 1 if this feature is already enabled for some domain being imported,
# or 0 if not
sub feature_import
{
my ($dname, $user, $db) = @_;
return &find_domain_server({ 'dom' => $dname }) ? 1 : 0;
}

# feature_setup(&domain)
# Called when this feature is added, with the domain object as a parameter
sub feature_setup
{
my ($d) = @_;

if (!$d->{'alias'}) {
	&nginx::lock_all_config_files();
	my $conf = &nginx::get_config();
	my $http = &nginx::find("http", $conf);

	# Pick ports
	my $tmpl = &virtual_server::get_template($d->{'template'});
	$d->{'web_port'} ||= $tmpl->{'web_port'} || 80;

	if ($d->{'virt6'}) {
		# Disable IPv6 default listen in default server
		foreach my $dserver (&nginx::find("server", $http)) {
			foreach my $l (&nginx::find("listen", $dserver)) {
				if ($l->{'words'}->[0] eq
				    "[::]:".$d->{'web_port'}) {
					my $name = &nginx::find_value("server_name",
							       $dserver);
					&$virtual_server::first_print(
					  &text('feat_setupdefault', $name));
					&nginx::save_directive($dserver, [ $l ], [ ]);
					&$virtual_server::second_print(
					  $virtual_server::text{'setup_done'});
					last;
					}
				}
			}
		}

	# Bump up server_names_hash if too low
	my $snh = &nginx::find_value("server_names_hash_bucket_size", $http);
	$snh ||= int((split(/\//, &nginx::get_default("server_names_hash_bucket_size")))[0]);
	if ($snh <= 32) {
		&nginx::save_directive($http, "server_names_hash_bucket_size",
				[ 128 ]);
		}

	# Create a whole new server
	&$virtual_server::first_print($text{'feat_setup'});

	# Create the server object
	my $server = { 'name' => 'server',
                       'type' => 1,
                       'words' => [ ],
                       'members' => [ ] };
	$server->{'file'} = &nginx::get_add_to_file($d->{'dom'});

	# Add domain name field
	push(@{$server->{'members'}},
		{ 'name' => 'server_name',
		  'words' => [ &domain_server_names($d) ] });

	# Add listen on the correct IP and port
	if ($config{'listen_mode'} eq '0') {
		# Just use port numbers
		push(@{$server->{'members'}},
			{ 'name' => 'listen',
			  'words' => [ $d->{'web_port'} ] });
		push(@{$server->{'members'}},
			{ 'name' => 'listen',
			'words' => [ '[::]:'. $d->{'web_port'} ] });
		}
	else {
		# Use IP and port
		my $portstr = $d->{'web_port'} == 80 ? ''
						     : ':'.$d->{'web_port'};
		if ($d->{'ip'}) {
			push(@{$server->{'members'}},
				{ 'name' => 'listen',
				  'words' => [ $d->{'ip'}.$portstr ] });
			}
		if ($d->{'ip6'}) {
			my $def = &nginx::get_default_server_param();
			push(@{$server->{'members'}},
				{ 'name' => 'listen',
				  'words' => [ '['.$d->{'ip6'}.']'.$portstr,
				       $d->{'virt6'} ? ( $def ) : ( ) ] });
			}
		}

	# Set the root correctly
	push(@{$server->{'members'}},
		{ 'name' => 'root',
		  'words' => [ &virtual_server::public_html_dir($d) ] });

	# Allow sensible index files
	push(@{$server->{'members'}},
                { 'name' => 'index',
		  'words' => [ 'index.php', 'index.htm', 'index.html' ] });

	# Add a location for the root
	#push(@{$server->{'members'}},
	#	{ 'name' => 'location',
	#	  'words' => [ '/' ],
	#	  'type' => 1,
	#	  'members' => [
	#		{ 'name' => 'root',
	#		  'words' => [ &virtual_server::public_html_dir($d) ] },
	#		],
	#	});

	# Add log files
	my $alog = &virtual_server::get_apache_template_log($d, 0);
	push(@{$server->{'members'}},
                { 'name' => 'access_log',
		  'words' => [ $alog ] });
	my $elog = &virtual_server::get_apache_template_log($d, 1);
	push(@{$server->{'members'}},
                { 'name' => 'error_log',
		  'words' => [ $elog ] });

	# Disable symlinks unless owners match
	push(@{$server->{'members'}},
                { 'name' => 'disable_symlinks',
		  'words' => [ 'if_not_owner' ] });

	# Add custom directives
	my $extra_dirs = $tmpl->{$module_name};
	$extra_dirs = $nginx::config{'extra_dirs'} if ($extra_dirs eq "");
	$extra_dirs = "" if (!$extra_dirs || $extra_dirs eq "none");
	if ($extra_dirs) {
		$extra_dirs = &virtual_server::substitute_domain_template(
				$extra_dirs, $d);
		push(@{$server->{'members'}},
		     &nginx::extra_dirs_to_directives($extra_dirs));
		}

	&nginx::save_directive($http, [ ], [ $server ]);
	&nginx::flush_config_file_lines();
	&nginx::create_server_link($server);
	&virtual_server::setup_apache_logs($d, $alog, $elog);
	&virtual_server::link_apache_logs($d, $alog, $elog);
	&virtual_server::register_post_action(\&print_apply_nginx, 1);
	$d->{'proxy_pass_mode'} ||= 0;
	$d->{'proxy_pass'} ||= "";
	if ($d->{'proxy_pass_mode'}) {
		&setup_nginx_proxy_pass($d);
		}
	&$virtual_server::second_print($virtual_server::text{'setup_done'});

	# Set up fcgid or FPM server
	my $mode = $d->{'default_php_mode'} || &virtual_server::template_to_php_mode($tmpl);
	delete($d->{'default_php_mode'});
	&$virtual_server::first_print($text{'feat_php'.$mode});

	# Create initial config block for running PHP scripts. The port gets
	# filled in later by save_domain_php_mode
	my @params = &list_fastcgi_params($server);
	push(@params, map { $_->{'words'} }
			  &nginx::find("fastcgi_param", $server));
	&nginx::save_directive($server, "fastcgi_param",
		[ map { { 'words' => $_ } } @params ]);
	
	# Add .well-known location work with proxy enabled sites
	my $wploc = { 'name' => 'location',
		     'words' => [ '^~', '/.well-known/' ],
		     'type' => 1,
		     'members' => [
			{ 'name' => 'try_files',
			  'words' => [ '$uri', '=404' ],
			},
		     ],
		   };
	&nginx::save_directive($server, [ ], [ $wploc ]);

	# Add location
	my $ploc = { 'name' => 'location',
		     'words' => [ '~', '\.php(/|$)' ],
		     'type' => 1,
		     'members' => [
				{ 'name' => 'try_files',
				  'words' => [ '$uri', '$fastcgi_script_name',
				               '=404' ],
				},
				{ 'name' => 'default_type',
				  'words' => [ 'application/x-httpd-php' ],
				},
				{ 'name' => 'fastcgi_split_path_info',
				  'words' => [ &split_quoted_string(
				                 '^(.+\.php)(/.+)$') ],
				},
		     ],
		   };
	&nginx::save_directive($server, [ ], [ $ploc ]);

	&nginx::flush_config_file_lines();

	# Setup the selected PHP mode
	&virtual_server::save_domain_php_mode($d, $mode);

	# A restore gets its CGI mode from the backed-up server block.
	my $cgimode = $d->{'notmplcgimode'} ? '' : $tmpl->{'web_cgimode'};
	if ($cgimode eq 'fcgiwrap' && &feature_web_supports_cgi()) {
		&feature_web_save_domain_cgi_mode($d, 'fcgiwrap');
		}
	elsif ($cgimode eq 'none') {
		&feature_web_save_domain_cgi_mode($d, '');
		}

	# Enable PHP logging
	if ($d->{'php_error_log'}) {
                &virtual_server::save_domain_php_error_log(
			$d, $d->{'php_error_log'});
                }
        elsif ($tmpl->{'php_log'}) {
                &virtual_server::save_domain_php_error_log(
			$d, &virtual_server::get_default_php_error_log($d));
                }

	&$virtual_server::second_print(
		$virtual_server::text{'setup_done'});

	# Add the user nginx runs as to the domain's group
	my $web_user = &get_nginx_user();
	if ($web_user && $web_user ne 'none') {
		&virtual_server::add_user_to_domain_group(
			$d, $web_user, 'setup_webuser');
		}

	# Create empty log files and make them writable by Nginx and
	# the domain owner
	foreach my $l ($alog, $elog) {
		my $fh = "LOG";
		&open_tempfile($fh, ">>$l", 0, 1);
		&close_tempfile($fh);
		&set_nginx_log_permissions($d, $l);
		}

	# Save HTML dirs
	&feature_find_web_html_cgi_dirs($d);

	# Setup webmail redirects
       if (&virtual_server::has_webmail_rewrite($d) &&
	   !$d->{'nowebmailredirect'}) {
                &virtual_server::add_webmail_redirect_directives($d, $tmpl, 0);
                }

	&nginx::unlock_all_config_files();
	return 1;
	}
else {
	# Add to existing one as an alias
	&$virtual_server::first_print($text{'feat_setupalias'});
	&nginx::lock_all_config_files();
	my $target = &virtual_server::get_domain($d->{'alias'});
	my $server = &find_domain_server($target);
	if (!$server) {
		&nginx::unlock_all_config_files();
		&$virtual_server::second_print(
			&text('feat_efind', $target->{'dom'}));
		return 0;
		}

	my $obj = &nginx::find("server_name", $server);
	foreach my $n (&domain_server_names($d)) {
		if (&indexoflc($n, @{$obj->{'words'}}) < 0) {
			push(@{$obj->{'words'}}, $n);
			}
		}
	&nginx::save_directive($server, "server_name", [ $obj ]);

	$d->{'web_port'} = 80;
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&virtual_server::register_post_action(\&print_apply_nginx);

	&$virtual_server::second_print($virtual_server::text{'setup_done'});
	return 1;
	}
}

# feature_modify(&domain, &old-domain)
# Change the Nginx domain name or home directory
sub feature_modify
{
my ($d, $oldd) = @_;

# Special case - converting an alias domain into a non-alias. Just delete and
# re-create
if ($oldd->{'alias'} && !$d->{'alias'}) {
	&feature_delete($oldd);
	&feature_setup($d);
	return 1;
	}

if (!$d->{'alias'}) {
	# Changing a real virtual host
	&nginx::lock_all_config_files();
	my $changed = 0;
	# Read log paths before changing the server's domain name
	my $old_alog = &get_nginx_log($oldd, 0);
	my $old_elog = &get_nginx_log($oldd, 1);
	my $need_restart = 0;

	# The directory feature has already moved logs inside the home directory
	if ($d->{'home'} ne $oldd->{'home'}) {
		foreach my $log ($old_alog, $old_elog) {
			$log =~ s/^\Q$oldd->{'home'}\E\//$d->{'home'}\//
				if (defined($log));
			}
		}

	# Update domain name in server_name
	if ($d->{'dom'} ne $oldd->{'dom'}) {
		&$virtual_server::first_print($text{'feat_modifydom'});
		my $server = &find_domain_server($oldd);
		if (!$server) {
			&$virtual_server::second_print(
				&text('feat_efind', $oldd->{'dom'}));
			return 0;
			}
		&recursive_change_directives($server, $oldd->{'dom'},
					     $d->{'dom'}, 0, 0, 1);
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		$changed++;
		}

	# Update home directory in all directives
	if ($d->{'home'} ne $oldd->{'home'}) {
		&$virtual_server::first_print($text{'feat_modifyhome'});
		my $server = &find_domain_server($d);
		if (!$server) {
			&$virtual_server::second_print(
				&text('feat_efind', $d->{'dom'}));
			return 0;
			}
		&recursive_change_directives(
			$server, $oldd->{'home'}, $d->{'home'}, 0, 0, 0);
		&recursive_change_directives(
			$server, $oldd->{'home'}.'/', $d->{'home'}.'/', 0, 1,0);
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		$changed++;
		}

	# Compute port suffixes
	my $port = $d->{'web_port'} == 80 ? '' : ':'.$d->{'web_port'};
	my $sslport = $d->{'web_sslport'} == 443 ? '' : ':'.$d->{'web_sslport'};

	# Update IPv4 address if changed, added or removed
	my $old_ip = $oldd->{'ip'} || "";
	my $new_ip = $d->{'ip'} || "";
	if ($old_ip ne $new_ip) {
		&$virtual_server::first_print($text{'feat_modifyip'});
		my $server = &find_domain_server($d);
		if (!$server) {
			&$virtual_server::second_print(
				&text('feat_efind', $d->{'dom'}));
			return 0;
			}
		my $u = &update_listen_ips($d, $server, $old_ip, $new_ip);
		$changed += $u;
		$need_restart += $u;

		# Remove IP in server_names
		if ($old_ip) {
			my $obj = &nginx::find("server_name", $server);
			my $idx = &indexof($old_ip, @{$obj->{'words'}});
			if ($idx >= 0) {
				splice(@{$obj->{'words'}}, $idx, 1);
				&nginx::save_directive(
					$server, "server_name", [ $obj ]);
				}
			}

		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	# Update IPv6 address (or add or remove)
	my $old_ip6 = $oldd->{'ip6'} ? "[".$oldd->{'ip6'}."]" : "";
	my $new_ip6 = $d->{'ip6'} ? "[".$d->{'ip6'}."]" : "";
	if ($old_ip6 ne $new_ip6) {
		&$virtual_server::first_print($text{'feat_modifyip6'});
		my $server = &find_domain_server($d);
		if (!$server) {
			&$virtual_server::second_print(
				&text('feat_efind', $d->{'dom'}));
			return 0;
			}
		my $u += &update_listen_ips($d, $server, $old_ip6, $new_ip6);
		$changed += $u;
		$need_restart += $u;
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	# Update port, if changed
	if ($d->{'web_port'} != $oldd->{'web_port'}) {
		&$virtual_server::first_print($text{'feat_modifyport'});
		my $server = &find_domain_server($d);
		if (!$server) {
			&$virtual_server::second_print(
				&text('feat_efind', $d->{'dom'}));
			return 0;
			}
		my @listen = &nginx::find("listen", $server);
		my @newlisten;
		foreach my $l (@listen) {
			my @w = @{$l->{'words'}};
			my $p = $w[0] =~ /:(\d+)$/ ? $1 : 80;
			if ($p == $oldd->{'web_port'} &&
			    $w[0] !~ /^\d+$/) {
				$w[0] =~ s/:\d+$//;
				$w[0] .= ":".$d->{'web_port'}
					if ($d->{'web_port'} != 80);
				}
			elsif ($w[0] eq $oldd->{'web_port'}) {
				$w[0] = $d->{'web_port'};
				}
			push(@newlisten, { 'words' => \@w });
			}
		&nginx::save_directive($server, "listen", \@newlisten);
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		$changed++;
		$need_restart++;
		}

	# Update proxy settings if needed
	if ($d->{'proxy_pass_mode'} ne $oldd->{'proxy_pass_mode'} ||
	    $d->{'proxy_pass'} ne $oldd->{'proxy_pass'}) {
		&$virtual_server::first_print($text{'feat_modifyproxy'});
		&remove_nginx_proxy_pass($oldd);
		&setup_nginx_proxy_pass($d);
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	# Rename log files if needed
	my $new_alog = &virtual_server::get_apache_template_log($d, 0);
	my $new_elog = &virtual_server::get_apache_template_log($d, 1);
	if (defined($old_alog) && defined($old_elog) && $old_alog ne $new_alog) {
		&$virtual_server::first_print($text{'feat_modifylog'});
		my $server = &find_domain_server($d);
		if (!$server) {
			&$virtual_server::second_print(
				&text('feat_efind', $oldd->{'dom'}));
			return 0;
			}
		&feature_change_web_access_log($d, $new_alog);
		&feature_change_web_error_log($d, $new_elog)
			if ($old_elog ne $new_elog);

		# Move access and error logs, keeping rotation suffixes
		foreach my $p ([ $old_alog, $new_alog ], [ $old_elog, $new_elog ]) {
			my ($old, $new) = @$p;
			next if ($old eq $new);
			foreach my $log (&virtual_server::all_log_files($old)) {
				my $newlog = $log;
				$newlog =~ s/^\Q$old\E/$new/;
				&rename_logged($log, $newlog);
				}
			}
		&virtual_server::link_apache_logs($d, $new_alog, $new_elog);
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	# Keep QUIC listeners aligned with any changed SSL listeners
	my $server = &find_domain_server($d);
	if ($changed && $server && &server_http3_enabled($server)) {
		$changed += &update_server_http3($d, $server, 1);
		}

	# Flush files and restart
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	if ($changed) {
		&virtual_server::register_post_action(\&print_apply_nginx, $need_restart);
		}

	# Rename config file name, if changed
	if ($d->{'dom'} ne $oldd->{'dom'}) {
		my $newfile = &nginx::get_add_to_file($d->{'dom'});
		my $server = &find_domain_server($d);
		if ((!$newfile || $server->{'file'} ne $newfile) &&
		    $server->{'file'} =~ /\Q$oldd->{'dom'}\E/) {
			&$virtual_server::first_print($text{'feat_modifyfile'});
			&nginx::delete_server_link($server);
			&rename_logged($server->{'file'}, $newfile);
			$server->{'file'} = $newfile;
			&nginx::create_server_link($server);
			&nginx::flush_config_cache();
			&$virtual_server::second_print(
				$virtual_server::text{'setup_done'});
			}
		}

	# Update fcgid user, by tearing down and re-running. Killing needs to
	# be done in the new home, as it may have been moved already
	if ($d->{'user'} ne $oldd->{'user'} ||
	    $d->{'home'} ne $oldd->{'home'}) {
		&$virtual_server::first_print($text{'feat_modifyphp'});
		my $oldd_copy = { %$oldd };
		my $mode = &feature_get_web_php_mode($d);
		if ($mode eq "fcgid") {
			$oldd_copy->{'home'} = $d->{'home'};
			&delete_php_fcgi_server($oldd_copy);
			&delete_php_fcgi_server($oldd);
			&setup_php_fcgi_server($d);
			}
		elsif ($mode eq "fpm") {
			&virtual_server::delete_php_fpm_pool($oldd);
			&virtual_server::create_php_fpm_pool($d);
			}
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	# The socket keeps its ID on rename. Refresh the worker's credentials
	# and migrate the handler if this site still uses a legacy socket.
	if (($d->{'user'} ne $oldd->{'user'} || $d->{'ugroup'} ne $oldd->{'ugroup'} ||
	     $d->{'dom'} ne $oldd->{'dom'}) && $d->{'nginx_fcgiwrap_port'}) {
		my $err = &prepare_fcgiwrap_server($d);
		my $port = &virtual_server::get_fcgiwrap_socket_file($d);
		if (!$err && $d->{'nginx_fcgiwrap_port'} ne $port) {
			$err = &reload_fcgiwrap_handlers();
			if (!$err) {
				&virtual_server::delete_legacy_fcgiwrap_server($oldd,
					$oldd->{'nginx_fcgiwrap_port'}, "/var/php-nginx");
				$d->{'nginx_fcgiwrap_port'} = $port;
				}
			}
		&$virtual_server::second_print($err) if ($err);
		}

	# Repair log access when the domain or its owner changes
	if ($d->{'user'} ne $oldd->{'user'} ||
	    $d->{'dom'} ne $oldd->{'dom'} ||
	    $d->{'gid'} ne $oldd->{'gid'} ||
	    $d->{'ugid'} ne $oldd->{'ugid'}) {
		my $alog = &get_nginx_log($d, 0);
		my $elog = &get_nginx_log($d, 1);
		foreach my $l ($alog, $elog) {
			&set_nginx_log_permissions($d, $l);
			}
		}

	# Add Nginx user to the group for the new domain
	if ($d->{'user'} ne $oldd->{'user'}) {
		my $web_user = &get_nginx_user();
		if ($web_user && $web_user ne 'none') {
			&virtual_server::add_user_to_domain_group(
				$d, $web_user, 'setup_webuser');
			}
		}

	if ($d->{'home'} ne $oldd->{'home'}) {
		# Update session dir and upload path in php.ini files
		my @fixes = (
                  [ "session.save_path", $oldd->{'home'}, $d->{'home'}, 1 ],
                  [ "upload_tmp_dir", $oldd->{'home'}, $d->{'home'}, 1 ],
                  );
                &virtual_server::fix_php_ini_files($d, \@fixes);
		}
	}
else {
	# Changing inside an alias
	&nginx::lock_all_config_files();
	my $changed = 0;

	# Change domain name in alias target
	if ($d->{'dom'} ne $oldd->{'dom'}) {
		&$virtual_server::first_print($text{'feat_modifyalias'});
		my $target = &virtual_server::get_domain($d->{'alias'});
		my $server = &find_domain_server($target);
		if (!$server) {
			&nginx::unlock_all_config_files();
			&$virtual_server::second_print(
				&text('feat_efind', $target->{'dom'}));
			return 0;
			}
		my $obj = &nginx::find("server_name", $server);
		foreach my $n (&domain_server_names($oldd)) {
			@{$obj->{'words'}} = grep { $_ ne $n }
						  @{$obj->{'words'}};
			}
		foreach my $n (&domain_server_names($d)) {
			push(@{$obj->{'words'}}, $n);
			}
		my $oldstar = &indexof("*.".$oldd->{'dom'}, @{$obj->{'words'}});
		if ($oldstar >= 0) {
			$obj->{'words'}->[$oldstar] = "*.".$d->{'dom'};
			}
		&nginx::save_directive($server, "server_name", [ $obj ]);
		$changed++;
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	# Flush files and restart
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	if ($changed) {
		&virtual_server::register_post_action(\&print_apply_nginx);
		}
	}
}

# feature_delete(&domain)
# Remove the Nginx virtual host for a domain
sub feature_delete
{
my ($d) = @_;

if (!$d->{'alias'}) {
	# Remove the whole server
	&$virtual_server::first_print($text{'feat_delete'});
	&nginx::lock_all_config_files();
	&virtual_server::remove_webmail_redirect_directives($d);
	my $mode = &feature_get_web_php_mode($d);
	my $conf = &nginx::get_config();
	my $http = &nginx::find("http", $conf);
	my $server = &find_domain_server($d);
	if (!$server) {
                &nginx::unlock_all_config_files();
                &$virtual_server::second_print(
                        &text('feat_efind', $d->{'dom'}));
                return 0;
		}
	my $alog = &get_nginx_log($d, 0);
	my $elog = &get_nginx_log($d, 1);
	&nginx::save_directive($http, [ $server ], [ ]);
	&normalize_http3_reuseport();
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&nginx::delete_server_link($server);
	&nginx::delete_server_file_if_empty($server);
	if ($mode eq "fcgid") {
		&delete_php_fcgi_server($d);
		}
	elsif ($mode eq "fpm") {
		&virtual_server::delete_php_fpm_pool($d);
		}
	&delete_fcgiwrap_server($d);
	&virtual_server::register_post_action(\&print_apply_nginx, 1);
	&$virtual_server::second_print($virtual_server::text{'setup_done'});

	# Remove log files too, if outside home
	if ($alog && !&is_under_directory($d->{'home'}, $alog)) {
		&$virtual_server::first_print($text{'feat_deletelogs'});
		&unlink_file($alog);
		if ($elog && !&is_under_directory($d->{'home'}, $elog)) {
			&unlink_file($elog);
			}
		&$virtual_server::second_print(
			$virtual_server::text{'setup_done'});
		}

	return 1;
	}
else {
	# Delete from alias
	&$virtual_server::first_print($text{'feat_deletealias'});
	&nginx::lock_all_config_files();
	my $target = &virtual_server::get_domain($d->{'alias'});
	my $server = &find_domain_server($target);
	if (!$server) {
		&nginx::unlock_all_config_files();
		&$virtual_server::second_print(
			&text('feat_efind', $target->{'dom'}));
		return 0;
		}

	my $obj = &nginx::find("server_name", $server);
	foreach my $n (&domain_server_names($d), "*.".$d->{'dom'}) {
		@{$obj->{'words'}} = grep { $_ ne $n } @{$obj->{'words'}};
		}
	&nginx::save_directive($server, "server_name", [ $obj ]);

	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&virtual_server::register_post_action(\&print_apply_nginx);

	&$virtual_server::second_print($virtual_server::text{'setup_done'});
	return 1;
	}
}

# feature_disable(&domain)
# Disable the website by adding a redirect from /
sub feature_disable
{
my ($d) = @_;
if ($d->{'alias'}) {
	# Disabling is the same as deletion for an alias
	my $target = &virtual_server::get_domain($d->{'alias'});
	if ($target->{'disabled'}) {
		return 1;
		}
	$d->{'disable_alias_nginx_delete'} = 1;
	return &feature_delete($d);
	}
else {
	&$virtual_server::first_print($text{'feat_disable'});
	&nginx::lock_all_config_files();
	my $server = &find_domain_server($d);
	if (!$server) {
                &nginx::unlock_all_config_files();
                &$virtual_server::second_print(
                        &text('feat_efind', $d->{'dom'}));
                return 0;
		}
	my $tmpl = &virtual_server::get_template($d->{'template'});
	my @locs = &nginx::find("location", $server);
	my ($clash) = grep { $_->{'words'}->[0] eq '~' &&
			     $_->{'words'}->[1] eq '/.*' } @locs;

	# Let the disabled-site regex override active proxy locations.
	&set_web_balancer_regex_protection($server, 0);

	if ($tmpl->{'disabled_url'} eq 'none') {
		# Disable is done via default website page
		my $def_tpl = &read_file_contents("$virtual_server::default_content_dir/index.html");
		my %hashtmp = %$d;
		%hashtmp = &virtual_server::populate_default_index_page($d, %hashtmp);
		$def_tpl = &virtual_server::replace_default_index_page($d, $def_tpl);
		$def_tpl = &virtual_server::substitute_virtualmin_template($def_tpl, \%hashtmp);
		my $msg = $tmpl->{'disabled_web'} eq 'none' ?
			$def_tpl :
			join("\n", split(/\t/, $tmpl->{'disabled_web'}));
		$msg = &virtual_server::substitute_domain_template($msg, $d);
		my $dis = &virtual_server::disabled_website_html($d);
		my $fh = "DISABLED";
		&open_lock_tempfile($fh, ">$dis");
		&print_tempfile($fh, $msg);
		&close_tempfile($fh);
		no warnings "once";
		&set_ownership_permissions(
			undef, undef, 0644, $virtual_server::disabled_website);
		use warnings "once";

		# Add location to force use of it
		if (!$clash) {
			$dis =~ /^(.*)(\/[^\/]+)$/;
			my ($disdir, $disfile) = ($1, $2);
			my $loc =
			    { 'name' => 'location',
			      'words' => [ '~', '/.*' ],
			      'type' => 1,
			      'members' => [
				{ 'name' => 'root',
				  'words' => [ $disdir ] },
				{ 'name' => 'rewrite',
				  'words' => [ '^/.*', $disfile, 'break' ] },
			      ],
			    };
			&nginx::save_directive($server, [ ], [ $loc ], $locs[0]);
			}
		}
	else {
		# Disable is done via redirect
		my $url = &virtual_server::substitute_domain_template(
				$tmpl->{'disabled_url'}, $d);
		if (!$clash) {
			my $loc =
			    { 'name' => 'location',
			      'words' => [ '~', '/.*' ],
			      'type' => 1,
			      'members' => [
				{ 'name' => 'rewrite',
				  'words' => [ '^/.*', $url, 'break' ] },
			      ],
			    };
			&nginx::save_directive($server, [ ], [ $loc ], $locs[0]);
			}
		}

	&nginx::flush_config_file_lines();
        &nginx::unlock_all_config_files();
        &virtual_server::register_post_action(\&print_apply_nginx);

	&$virtual_server::second_print($virtual_server::text{'setup_done'});
	}
}

# feature_enable(&domain)
# Undo the effects of feature_disable
sub feature_enable
{
my ($d) = @_;
if ($d->{'alias'}) {
	# Enabling alias is the same as re-setting it up
	if ($d->{'disable_alias_nginx_delete'}) {
		delete($d->{'disable_alias_nginx_delete'});
		return &feature_setup($d);
		}
	return 1;
	}
else {
	&$virtual_server::first_print($text{'feat_enable'});
	&nginx::lock_all_config_files();
	my $server = &find_domain_server($d);
	if (!$server) {
                &nginx::unlock_all_config_files();
                &$virtual_server::second_print(
                        &text('feat_efind', $d->{'dom'}));
                return 0;
		}

	my @locs = &nginx::find("location", $server);
	my ($loc) = grep { $_->{'words'}->[0] eq '~' &&
			   $_->{'words'}->[1] eq '/.*' } @locs;
	if ($loc) {
		my $rewrite = &nginx::find_value("rewrite", $loc);
		if ($rewrite eq '^/.*') {
			&nginx::save_directive($server, [ $loc ], [ ]);
			}
		}

	# Restore proxy precedence over PHP and other regex handlers.
	&set_web_balancer_regex_protection($server, 1);

	&nginx::flush_config_file_lines();
        &nginx::unlock_all_config_files();
        &virtual_server::register_post_action(\&print_apply_nginx);

	&$virtual_server::second_print($virtual_server::text{'setup_done'});
	}
}

# feature_validate(&domain)
# Checks if this feature is properly setup for the virtual server, and returns
# an error message if any problem is found
sub feature_validate
{
my ($d) = @_;

# Does server exist?
my $server = &find_domain_server($d);
return &text('feat_evalidate',
	"<tt>".&virtual_server::show_domain_name($d)."</tt>") if (!$server);

# Check root directory
if (!$d->{'alias'}) {
	my $rootdir = &nginx::find_value("root", $server);
	my $phd = &virtual_server::public_html_dir($d);
	return &text('feat_evalidateroot',
		      "<tt>".&html_escape($rootdir)."</tt>",
		      "<tt>".&html_escape($phd)."</tt>") if ($rootdir ne $phd);
	}

# Is alias target what we expect?
if ($d->{'alias'}) {
	my $target = &virtual_server::get_domain($d->{'alias'});
	my $targetserver = &find_domain_server($target);
	return &text('feat_evalidatetarget',
		     "<tt>".&virtual_server::show_domain_name($target)."</tt>")
		if (!$targetserver);
	return &text('feat_evalidatediff',
		     "<tt>".&virtual_server::show_domain_name($target)."</tt>")
		if ($targetserver ne $server);
	}

# Check for IPs and port
if (!$d->{'alias'}) {
	my @listen = &nginx::find_value("listen", $server);
	if ($d->{'ip'}) {
		my $found = 0;
		foreach my $l (@listen) {
			$found++ if ($l eq $d->{'ip'} &&
				      $d->{'web_port'} == 80 ||
				     $l =~ /^\Q$d->{'ip'}\E:(\d+)$/ &&
				      $d->{'web_port'} == $1);
			$found++ if ($l eq $d->{'web_port'} &&
				     $config{'listen_mode'} eq '0');
			}
		$found || return &text('feat_evalidateip',
				       $d->{'ip'}, $d->{'web_port'});
		}
	if ($d->{'virt6'}) {
		my $found6 = 0;
		foreach my $l (@listen) {
			$found6++ if ($l eq "[".$d->{'ip6'}."]" &&
				       $d->{'web_port'} == 80 ||
				      $l =~ /^\[\Q$d->{'ip6'}\E\]:(\d+)$/ &&
				       $d->{'web_port'} == $1);
			$found6++ if ($l eq $d->{'web_port'} &&
				      $config{'listen_mode'} eq '0');
			}
		$found6 || return &text('feat_evalidateip6',
					$d->{'ip6'}, $d->{'web_port'});
		}
	}

# Check the listening socket even when the CGI worker is idle.
if ($d->{'nginx_fcgiwrap_port'}) {
	my $st = &virtual_server::get_fcgiwrap_status($d);
	if ($st == 0) {
		return $text{'feat_efcgiwrapunit'};
		}
	elsif ($st == 1) {
		return $text{'feat_efcgiwrapsocket'};
		}
	}

return undef;
}

# feature_webmin(&main-domain, &all-domains)
# Returns a list of webmin module names and ACL hash references to be set for
# the Webmin user when this feature is enabled
# (optional)
sub feature_webmin
{
my ($d, $alld) = @_;
my @doms = grep { $_->{$module_name} } @$alld;
my @dnames = map { $_->{'dom'} } @doms;
if (@doms) {
	# Grant access to Nginx module
	my @rv;
	push(@rv, [ &nginx_webmin_module(),
		   { 'vhosts' => join(' ', @dnames),
		     'root' => $d->{'home'},
		     'noconfig' => 1,
		     'global' => 0,
		     'logs' => 0,
		     'user' => $d->{'user'},
		     'edit' => 0,
		     'stop' => 0,
		     'create' => 0,
		   } ] );

	# Grant access to system logs
	my @extras;
	foreach my $sd (@doms) {
		push(@extras, &get_nginx_log($sd, 0));
		push(@extras, &get_nginx_log($sd, 1));
		}
	@extras = &unique(@extras);
	push(@rv, [ "logviewer",
		    { 'extras' => join("\t", @extras),
		      'any' => 0,
		      'noconfig' => 1,
		      'noedit' => 1,
		      'syslog' => 0,
		      'others' => 0 } ]);

	# Grant access to phpini module
	my @pconfs;
	foreach my $sd (grep { $_->{$module_name} } @$alld) {
		my $mode = &feature_get_web_php_mode($sd);
		if ($mode ne "fpm") {
			# Allow access to .ini files
			foreach my $ini (&virtual_server::list_domain_php_inis($sd)) {
				my @st = stat($ini->[1]);
                                if (@st && $st[4] == $sd->{'uid'}) {
					push(@pconfs, $ini->[1]."=".
					  &text('webmin_phpini', $sd->{'dom'}));
					}
				}
			}
		elsif ($mode eq "fpm") {
			# Allow access to FPM configs for PHP overrides
			$sd->{'php_fpm_version'} = &resolve_php_fpm_version($sd);
			my $conf = &virtual_server::get_php_fpm_config($sd);
			if ($conf) {
				my $file = $conf->{'dir'}."/".$sd->{'id'}.".conf";
				push(@pconfs, $file."=".&text('webmin_phpini', $sd->{'dom'}));
				}
			}
		}
	if (@pconfs) {
		push(@rv, [ "phpini",
			    { 'php_inis' => join("\t", @pconfs), 
			      'noconfig' => 1,
			      'global' => 0,
			      'anyfile' => 0,
			      'user' => $d->{'user'},
			      'manual' => 1 } ]);
		}

	return @rv;
	}
else {
	return ( );
	}
}

# feature_modules()
# Returns a list of the modules that domain owners with this feature may be
# granted access to. Used in server templates and server owner limits.
sub feature_modules
{
return ( [ &nginx_webmin_module(), $text{'feat_module'}, undef,
		   'config_avail', $module_name ] );
}

# feature_links(&domain)
# Returns an array of link objects for webmin modules for this feature
sub feature_links
{
my ($d) = @_;
my $server = &find_domain_server($d);
return ( ) if (!$server);

# Link to edit Nginx config for domain
my @rv = ( { 'mod' => &nginx_webmin_module(),
	     'desc' => $text{'feat_edit'},
	     'page' => 'edit_server.cgi?id='.&nginx::server_id($server),
	     'cat' => 'web' } );

# Links to logs
foreach my $log ([ 0, $text{'links_anlog'} ],
		 [ 1, $text{'links_enlog'} ]) {
	my $lf = &get_nginx_log($d, $log->[0]);
	if ($lf) {
		my $param = &virtual_server::master_admin() ? "file" : "extra";
		push(@rv, { 'mod' => 'logviewer',
			    'desc' => $log->[1],
			    'page' => "view_log.cgi?view=1&nonavlinks=1".
				      "&linktitle=".&urlize($log->[1])."&".
				      "$param=".&urlize($lf),
			    'cat' => 'logs',
			  });
		}
	}

# Link to PHP log, if enabled
my $phplog;
if (defined(&virtual_server::get_domain_php_error_log)) {
	$phplog = &virtual_server::get_domain_php_error_log($d);
	}
if ($phplog) {
        my $param = &virtual_server::master_admin() ? "file" : "extra";
        push(@rv, { 'mod' => 'logviewer',
                    'desc' => $text{'links_phplog'},
                    'page' => "view_log.cgi?view=1&nonavlinks=1".
                              "&linktitle=".&urlize($text{'links_phplog'})."&".
                              "$param=".&urlize($phplog),
                    'cat' => 'logs',
                  });
        }

# Links to edit PHP configs
my $mode = &feature_get_web_php_mode($d);
if ($mode eq "fcgid") {
	# Link to edit per-version php.ini files
	my @dirs = &virtual_server::list_domain_php_directories($d);
	foreach my $ini (&virtual_server::find_domain_php_ini_files($d)) {
		push(@rv, { 'mod' => 'phpini',
			    'desc' => $ini->[0] ?
				&text('links_phpini2', $ini->[0]) :
				&text('links_phpini'),
			    'page' => 'list_ini.cgi?file='.
					&urlize($ini->[1]),
			    'cat' => 'services',
			  }) if ($dirs[0]->{'version'} == $ini->[0]);
		}
	}
elsif ($mode eq "fpm") {
	# Link to edit FPM configs with PHP settings
	$d->{'php_fpm_version'} = &resolve_php_fpm_version($d);
	my $conf = &virtual_server::get_php_fpm_config($d);
	if ($conf) {
		my $file = $conf->{'dir'}."/".$d->{'id'}.".conf";
		push(@rv, { 'mod' => 'phpini',
			    'desc' => &text('links_phpini'),
			    'page' => 'list_ini.cgi?file='.&urlize($file),
			    'cat' => 'services',
			  });
		}
	}

return @rv;
}

# print_apply_nginx([full-restart])
# Restart Nginx, and print a message
sub print_apply_nginx
{
my ($restart) = @_;
&$virtual_server::first_print($restart ? $text{'feat_apply2'}
				       : $text{'feat_apply'});
if (&nginx::is_nginx_running()) {
	my $test;
	if ($virtual_server::config{'check_apache'}) {
		$test = &nginx::test_config();
		if ($test && $test =~ /Cannot\s+assign/i) {
			# Maybe new address has just come up .. wait 5 seconds
			# and re-try
			sleep(5);
			$test = &nginx::test_config();
			}
		}
	if ($test) {
		# Config test failed
		&$virtual_server::second_print(
		    &text('feat_econfig2', "<tt>".&html_escape($test)."</tt>"));
		}
	elsif ($restart) {
		# Needs a full restart
		my $err = &nginx::stop_nginx();
		$err = &nginx::start_nginx() if (!$err);
		if ($err) {
			&$virtual_server::second_print(
			    &text('feat_estart',
				  "<tt>".&html_escape($err)."</tt>"));
			}
		else {
			&$virtual_server::second_print(
				$virtual_server::text{'setup_done'});
			}
		}
	else {
		# Attempt a graceful restart
		my $err = &nginx::apply_nginx();
		if ($err) {
			&$virtual_server::second_print(
			    &text('feat_eapply',
				  "<tt>".&html_escape($err)."</tt>"));
			}
		else {
			&$virtual_server::second_print(
				$virtual_server::text{'setup_done'});
			}
		}
	}
else {
	# Nginx is not running!
	&$virtual_server::second_print($text{'feat_notrunning'});
	}
}

# feature_provides_web()
sub feature_provides_web
{
return 1;	# Nginx is a webserver
}

sub feature_web_supports_suexec
{
return -1;		# PHP is always run as domain owner
}

sub feature_web_supports_cgi
{
# fcgiwrap sockets are created by systemd.
return &has_command("fcgiwrap") && &foreign_installed("systemd") ? 1 : 0;
}

sub feature_web_supported_php_modes
{
my @rv = ('none');
if (&virtual_server::get_php_fpm_config()) {
	push(@rv, 'fpm');
	}
push(@rv, 'fcgid');
return @rv;
}

# feature_get_web_php_mode(&domain)
sub feature_get_web_php_mode
{
my ($d) = @_;
my $server = &find_domain_server($d);
$server || return undef;
my @locs = &nginx::find("location", $server);
my ($loc) = grep { $_->{'words'}->[0] eq '~' &&
		   ($_->{'words'}->[1] eq '\.php$' ||
		    $_->{'words'}->[1] eq '\.php(/|$)') } @locs;
if ($loc) {
	my ($pass) = &nginx::find("fastcgi_pass", $loc);
	if ($pass && $pass->{'words'}->[0] =~ /^(localhost|127\.0\.0\.1|unix):(.*)$/) {
		if (($1 eq "localhost" || $1 eq "127.0.0.1" || $1 eq "unix") &&
		     $2 && $2 !~ /\.sock\/socket/) {
			return 'fpm';
			}
		else {
			return 'fcgid';
			}
		}
	}
return 'none';
}

# feature_save_web_php_mode(&domain, mode)
sub feature_save_web_php_mode
{
my ($d, $mode) = @_;
my $tmpl = &virtual_server::get_template($d->{'template'});
my $splitre = '^(.+\.php)(/.+)$';
my $oldmode = &feature_get_web_php_mode($d) || "";
if ($oldmode eq "fpm" && $mode ne "fpm") {
	# Shut down FPM pool
	&virtual_server::delete_php_fpm_pool($d);
	}
elsif ($oldmode eq "fcgid" && $mode ne "fcgid") {
	# Shut down FCGI server
	&delete_php_fcgi_server($d);
	delete($d->{'nginx_php_port'});
	}

my $port;
if ($mode eq "fcgid" && ($oldmode ne "fcgid" || !$d->{'nginx_php_port'})) {
	# Setup FCGI server on a new port
	my $ok;
	$d->{'nginx_php_version'} ||= $tmpl->{'web_phpver'};
	$d->{'nginx_php_children'} ||= $config{'child_procs'} ||
				       $tmpl->{'web_phpchildren'} || 0;
	($ok, $port) = &setup_php_fcgi_server($d);
	$ok || return $port;
	$d->{'nginx_php_port'} = $port;
	}
elsif ($mode eq "fpm" && ($oldmode ne "fpm" || !$d->{'php_fpm_port'})) {
	# Setup FPM pool
	my @avail = &virtual_server::list_available_php_versions($d, "fpm");
	@avail || &error("No FPM versions found!");
	$d->{'php_fpm_version'} =
		&resolve_php_fpm_version($d, \@avail, 1);
	&virtual_server::create_php_fpm_pool($d);
	my $listen = &virtual_server::get_php_fpm_config_value($d, "listen");
	if ($listen =~ /^\S+:(\d+)$/ ||
	    $listen =~ /^(\d+)$/ ||
	    $listen =~ /^(\/\S+)$/) {
		$port = $1;
		}
	$port ||= $d->{'php_fpm_port'} ||
		  &virtual_server::get_php_fpm_socket_file($d);
	}

# Read the PHP location only after pool setup and config locking.
my $server = &find_lock_domain_server($d);
return &text('feat_efind', $d->{'dom'}) if (!$server);
my @locs = &nginx::find("location", $server);
my ($loc) = grep { $_->{'words'}->[0] eq '~' &&
		   ($_->{'words'}->[1] eq '\.php$' ||
		    $_->{'words'}->[1] eq '\.php(/|$)') } @locs;

if ($port) {
	# Keep fastcgi_split_path_info inside the PHP location block, and
	# replace that block with the standard handler configuration;
	# replacing the whole block avoids partial section updates that can
	# otherwise pull following sibling blocks into the PHP location
	my $newloc = &get_php_location_struct($loc, $port, $splitre);
	&nginx::save_directive($server, "fastcgi_split_path_info", [ ]);
	if ($loc) {
		my $idx = &indexof($loc, @{$server->{'members'}});
		my $before = $idx >= 0 ? $server->{'members'}->[$idx+1] : undef;
		&nginx::save_directive($server, [ $loc ], [ ]);
		&nginx::save_directive($server, [ ], [ $newloc ], $before);
		}
	else {
		&nginx::save_directive($server, [ ], [ $newloc ]);
		}
	&nginx::flush_config_file_lines();
	&virtual_server::register_post_action(\&print_apply_nginx);
	}
elsif ($mode eq 'none') {
	# Replace the PHP location block with its disabled form
	if ($loc) {
		# Rebuild the whole location block instead of editing directives
		# in place, and put the disabled block back in the same position
		# Keep this directive inside the PHP location block only
		&nginx::save_directive($server, "fastcgi_split_path_info", [ ]);

		# Build the disabled PHP block while preserving any unrelated
		# custom directives that already exist in this location
		my $locdeftype = &get_php_disabled_location_struct($loc);
		my $idx = &indexof($loc, @{$server->{'members'}});
		my $before = $idx >= 0 ? $server->{'members'}->[$idx+1] : undef;

		# Remove the old PHP location and insert the disabled one before
		# the next sibling, so surrounding locations and if blocks stay
		# put
		&nginx::save_directive($server, [ $loc ], [ ]);
		&nginx::save_directive($server, [ ], [ $locdeftype ], $before);
		&nginx::flush_config_file_lines();
		&virtual_server::register_post_action(\&print_apply_nginx);
		}
	}
&nginx::unlock_all_config_files();
return undef;
}

# feature_list_web_php_directories(&domain)
# Only one version is supported in Nginx
sub feature_list_web_php_directories
{
my ($d) = @_;
my $mode = &feature_get_web_php_mode($d);
my @avail = &virtual_server::list_available_php_versions($d, $mode);
if ($mode eq 'fcgid') {
	# Map from the PHP FPM binary to the version number
	my ($defver) = &get_domain_php_version($d);
	my $phpcmd = &find_php_fcgi_server($d);
	if ($phpcmd) {
		foreach my $vers (@avail) {
			if ($vers->[1] && $vers->[1] eq $phpcmd) {
				$defver = $vers->[0];
				}
			}
		}
	return ( { 'dir' => &virtual_server::public_html_dir($d),
		   'mode' => 'fcgid',
		   'version' => $defver } );
	}
elsif ($mode eq 'fpm') {
	return ( ) if (!@avail);

	# Prefer the real pool version over a stale saved version
	my $ver = &resolve_php_fpm_version($d, \@avail);
	my ($a) = grep { $_->[0] eq $ver } @avail;
	if (!$a) {
		# Selected version doesn't exist .. assume highest available
		$a = $avail[-1];
		}
	return ( { 'dir' => &virtual_server::public_html_dir($d),
		   'version' => $a->[0],
		   'mode' => $mode } );
	}
return ( );	# Should never happen
}

# feature_save_web_php_directory(&domain, dir, version)
# Change the PHP version for the whole site
sub feature_save_web_php_directory
{
my ($d, $dir, $ver) = @_;
$dir eq &virtual_server::public_html_dir($d) ||
	return $text{'feat_ephpdir'};
my $mode = &feature_get_web_php_mode($d);
my @avail = &virtual_server::list_available_php_versions($d, $mode);
if ($mode eq "fpm") {
	# If the FPM version changed, just reset up
	my $currver = &resolve_php_fpm_version($d, \@avail, 1);
	if ($ver ne $currver) {
		&virtual_server::delete_php_fpm_pool($d);
		$d->{'php_fpm_version'} = $ver;
		&virtual_server::lock_domain($d);
		&virtual_server::save_domain($d);
		&virtual_server::unlock_domain($d);
		&virtual_server::create_php_fpm_pool($d);
		}
	}
else {
	# Assume this is FCGId mode

	# Get the current version
	my @dirs = &virtual_server::list_domain_php_directories($d);
	my $phpver_curr = $dirs[0]->{'version'};
	# Change if needed
	if (!$phpver_curr || $phpver_curr ne $ver || !$d->{'nginx_php_version'}) {
		$d->{'nginx_php_version'} = $ver;
		&virtual_server::lock_domain($d);
		&virtual_server::save_domain($d);
		&virtual_server::unlock_domain($d);
		&delete_php_fcgi_server($d);
		&setup_php_fcgi_server($d);
		}
	}

&virtual_server::create_php_ini_link($d, $mode);
&virtual_server::create_php_bin_links($d, $mode);

return undef;
}

# feature_delete_web_php_directory(&domain, dir)
# Cannot delete the PHP version for a directory ever, so this does nothing
sub feature_delete_web_php_directory
{
my ($d, $dir) = @_;
}

# feature_get_fcgid_max_execution_time(&domain)
# Returns the timeout set by fastcgi_read_timeout
sub feature_get_fcgid_max_execution_time
{
my ($d) = @_;
my $server = &find_domain_server($d);
my $maxexectime = $virtual_server::max_php_fcgid_timeout || 9999;
if ($server) {
	my $ver = &nginx::get_nginx_version();
	$ver =~ s/^(\d+\.\d+)(.*)/$1/;
	if ($ver >= 1.6) {
		# New format directive
		my ($t) = grep { $_->{'words'}->[0] eq "read_timeout" }
			     &nginx::find("fastcgi_param", $server);
		my $v = $t ? $t->{'words'}->[1] : undef;
		return !$v ? undef : $v == $maxexectime ? undef : $v;
		}
	else {
		# Old format directive
		my $t = &nginx::find_value("fastcgi_read_timeout", $server);
		return $t == $maxexectime ? undef : $t if ($t);
		}
	return &nginx::get_default("fastcgi_read_timeout");
	}
}

# feature_set_fcgid_max_execution_time(&domain, timeout)
# Sets the fcgi timeout with fastcgi_read_timeout
sub feature_set_fcgid_max_execution_time
{
my ($d, $max) = @_;
&nginx::lock_all_config_files();
my $server = &find_domain_server($d);
my $maxexectime = $virtual_server::max_php_fcgid_timeout || 9999;
if ($server) {
	my $ver = &nginx::get_nginx_version();
	$ver =~ s/^(\d+\.\d+)(.*)/$1/;
	if ($ver >= 1.6) {
		# New format directive
		my @p = &nginx::find("fastcgi_param", $server);
		@p = grep { $_->{'words'}->[0] ne 'read_timeout' } @p;
		push(@p, { 'name' => 'fastcgi_param',
			   'words' => [ "read_timeout", ($max || $maxexectime) ] });
		&nginx::save_directive($server, "fastcgi_param", \@p);
		}
	else {
		# Old format directive
		&nginx::save_directive($server, "fastcgi_read_timeout",
			        [ $max || $maxexectime ]);
		}
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
}

# feature_restart_web_php(&domain)
# Restart the fcgi server for this domain, if one is running
sub feature_restart_web_php
{
my ($d) = @_;
if ($d->{'nginx_php_port'}) {
	&foreign_require("init");
	my $name = &init_script_name($d);
	&init::restart_action($name);
	}
}

# feature_restart_web()
# Applies the webserver configuration
sub feature_restart_web
{
&print_apply_nginx();
}

# feature_restart_web_command()
# Returns the Nginx log rotation command
sub feature_restart_web_command
{
return $config{'rotate_cmd'} || $config{'apply_cmd'};
}

# feature_get_web_php_children(&domain)
# Defaults to 1, but can be changed by environment variable
sub feature_get_web_php_children
{
my ($d) = @_;
my $mode = &feature_get_web_php_mode($d);
my $childrenmax = &virtual_server::get_php_max_children_allowed();
if ($mode eq "fcgid") {
	# Stored in the domain's config
	return $d->{'nginx_php_children'} || 0;
	}
elsif ($mode eq "fpm") {
	# Read from FPM config file
	$d->{'php_fpm_version'} = &resolve_php_fpm_version($d);
	my $conf = &virtual_server::get_php_fpm_config($d);
	return -1 if (!$conf);
	my $childs = &virtual_server::get_php_fpm_pool_config_value(
			$conf, $d->{'id'}, "pm.max_children");
	return !$childs ? $childs :
	       $childs == $childrenmax ? 0 : $childs;
	}
else {
	return undef;
	}
}

# feature_save_web_php_children(&domain, children)
# Update the PHP init script and running process with the new child count
sub feature_save_web_php_children
{
my ($d, $children) = @_;
my $childrenmax = &virtual_server::get_php_max_children_allowed();
$d->{'nginx_php_children'} ||= 0;
if ($children != $d->{'nginx_php_children'}) {
	my $children_curr = $d->{'nginx_php_children'} ||
						&virtual_server::get_domain_php_children($d);
	$d->{'nginx_php_children'} = $children;
	my $mode = &feature_get_web_php_mode($d);
	if ($mode eq "fcgid") {
		# Set in the fcgid init script / command line
		&delete_php_fcgi_server($d);
		&setup_php_fcgi_server($d);
		}
	elsif ($mode eq "fpm") {
		# Set in the FPM config
		$d->{'php_fpm_version'} =
			&resolve_php_fpm_version($d, undef, 1);
		my $conf = &virtual_server::get_php_fpm_config($d);
		return 0 if (!$conf);
		$children = $childrenmax if ($children == 0);  # Use recommended default
		
		&virtual_server::save_php_fpm_pool_config_value(
			$conf, $d->{'id'}, "pm.max_children", $children);

		if ($children != $children_curr) {
			&virtual_server::save_php_fpm_pool_config_value(
				$conf, $d->{'id'}, "pm.start_servers",
					&virtual_server::get_php_start_servers($children));

			&virtual_server::save_php_fpm_pool_config_value(
				$conf, $d->{'id'}, "pm.min_spare_servers",
					&virtual_server::get_php_min_spare_servers($children));

			&virtual_server::save_php_fpm_pool_config_value(
				$conf, $d->{'id'}, "pm.max_spare_servers",
					&virtual_server::get_php_max_spare_servers($children));
			}
		}
	&virtual_server::lock_domain($d);
	&virtual_server::save_domain($d);
	&virtual_server::unlock_domain($d);
	}
return undef;
}

# feature_startstop()
# Returns info for restarting Nginx
sub feature_startstop
{
my $pid = &nginx::is_nginx_running();
my @links = ( { 'link' => '/' . &nginx_webmin_module() . '/',
		'desc' => $text{'feat_manage'},
		'manage' => 1 } );
if ($pid) {
	return ( { 'status' => 1,
		   'name' => $text{'feat_sname'},
		   'desc' => $text{'feat_sstop'},
		   'restartdesc' => $text{'feat_srestart'},
		   'longdesc' => $text{'feat_sstopdesc'},
		   'links' => \@links } );
	}
else {
	return ( { 'status' => 0,
		   'name' => $text{'feat_sname'},
		   'desc' => $text{'feat_sstart'},
		   'longdesc' => $text{'feat_sstartdesc'},
		   'links' => \@links } );
	}
}

# feature_stop_service()
# Stop the Nginx webserver, from the System Information page
sub feature_stop_service
{
return &nginx::stop_nginx();
}

# feature_start_service()
# Start the Nginx webserver, from the System Information page
sub feature_start_service
{
return &nginx::start_nginx();
}

# feature_bandwidth(&domain, start, &bw-hash)
# Searches through log files for records after some date, and updates the
# day counters in the given hash
sub feature_bandwidth
{
my ($d, $start, $bwinfo) = @_;
my @logs = ( &get_nginx_log($d, 0) );
return if ($d->{'alias'} || $d->{'subdom'}); # never accounted separately
my $max_ltime = $start;
foreach my $l (&unique(@logs)) {
	foreach my $f (&virtual_server::all_log_files($l, $max_ltime)) {
		local $_;
		my $LOG;
		if ($f =~ /\.gz$/i) {
			open($LOG, "<", "gunzip -c ".quotemeta($f)." |");
			}
		elsif ($f =~ /\.Z$/i) {
			open($LOG, "<", "uncompress -c ".quotemeta($f)." |");
			}
		else {
			open($LOG, "<", $f);
			}
		while(<$LOG>) {
			if (/^(\S+)\s+(\S+)\s+(\S+)\s+\[(\d+)\/(\S+)\/(\d+):(\d+):(\d+):(\d+)\s+(\S+)\]\s+"([^"]*)"\s+(\S+)\s+(\S+)/) {
				# Valid-looking log line .. work out the time
				no warnings "once";
				my $ltime = timelocal($9, $8, $7, $4, $virtual_server::apache_mmap{lc($5)}, $6-1900);
				use warnings "once";
				if ($ltime > $start) {
					my $day = int($ltime / (24*60*60));
					$bwinfo->{"web_".$day} += $13;
					}
				$max_ltime = $ltime if ($ltime > $max_ltime);
				}
			}
		close($LOG);
		}
	}
return $max_ltime;
}

# feature_get_web_domain_star(&domain)
# Checks if all sub-domains are matched for this domain
sub feature_get_web_domain_star
{
my ($d) = @_;
my $server = &find_domain_server($d);
return undef if (!$server);
my $obj = &nginx::find("server_name", $server);
foreach my $w (@{$obj->{'words'}}) {
	if ($w eq "*.".$d->{'dom'}) {
		return 1;
		}
	}
return 0;
}

# feature_save_web_domain_star(&domain, star)
# Add *.domain to server_name if missing
sub feature_save_web_domain_star
{
my ($d, $star) = @_;
my $server = &find_lock_domain_server($d);
return undef if (!$server);
my $obj = &nginx::find("server_name", $server);
my $idx = &indexof("*.".$d->{'dom'}, @{$obj->{'words'}});
if ($star && $idx < 0) {
	# Need to add
	push(@{$obj->{'words'}}, "*.".$d->{'dom'});
	&nginx::save_directive($server, "server_name", [ $obj ]);
	}
elsif (!$star && $idx >= 0) {
	# Need to remove
	splice(@{$obj->{'words'}}, $idx, 1);
	&nginx::save_directive($server, "server_name", [ $obj ]);
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
}

# feature_get_web_log(&domain, errorlog)
# Returns the path to the access or error log
sub feature_get_web_log
{
my ($d, $errorlog) = @_;
return &get_nginx_log($d, $errorlog);
}

sub feature_supports_web_redirects
{
return 1;	# Always supported
}

sub feature_supports_web_host_redirects
{
return 1;
}

# feature_supports_web_redirect_part_options()
# Lets the core UI expose filename/query controls for nginx redirects.
sub feature_supports_web_redirect_part_options
{
return 1;
}

# append_web_redirect_subpath(destination, path-part)
# Inserts a captured path part before any destination query string or fragment.
sub append_web_redirect_subpath
{
my ($dest, $part) = @_;
my $suffix = "";
if ($dest =~ s/([?#].*)\z//) {
	$suffix = $1;
	}
return $dest.$part.$suffix;
}

# remove_web_redirect_subpath(destination)
# Removes a generated $1 path part while preserving query strings/fragments.
sub remove_web_redirect_subpath
{
my ($dest) = @_;
$dest =~ s/\$1([?#].*)?\z/$1 || ""/e;
return $dest;
}

# quote_web_redirect_path_re(path)
# Quotes a UI path for nginx's PCRE syntax. Do not use Perl \Q...\E here.
sub quote_web_redirect_path_re
{
my ($path) = @_;
my $pathre = quotemeta($path);
$pathre =~ s!\\/!/!g;
return $pathre;
}

# unquote_web_redirect_path_re(regex-path)
# Reverses quote_web_redirect_path_re, returning undef for custom regexes.
sub unquote_web_redirect_path_re
{
my ($pathre) = @_;
if ($pathre =~ /^\\Q(\/.*)\\E\z/) {
	# Older generated rules used Perl's \Q...\E quoting, which nginx
	# does not support. Accept it while listing so users can remove them.
	return $1;
	}
my $path = "";
while (length($pathre)) {
	if ($pathre =~ s/^\\([^A-Za-z0-9])//) {
		$path .= $1;
		}
	elsif ($pathre =~ s/^([A-Za-z0-9_\/]+)//) {
		$path .= $1;
		}
	else {
		# Not a literal path generated by quote_web_redirect_path_re.
		# Leave arbitrary regex rewrites alone.
		return undef;
		}
	}
return $path;
}

# make_web_alias_rewrite(path, destination-uri, regexp, exact)
# Returns the regex and replacement for an internal directory alias. The
# generated rule will not rewrite its own internal destination a second time.
sub make_web_alias_rewrite
{
my ($path, $dest, $regexp, $exact) = @_;
my $trailingslash = $path ne '/' && $path =~ m{/$};
my $matchpath = $path;
$matchpath =~ s{/$}{} if ($trailingslash);
my $pathbase = $path;
$pathbase =~ s{/+\z}{} if ($pathbase ne '/');
my $destslash = $dest ne '/' && $dest =~ m{/$};
$dest =~ s{/+\z}{} if ($dest ne '/');

my $re;
if ($path eq '/') {
	my @exclude = ('\\.well-known(?:/|$)');
	if ($dest ne '/') {
		(my $destpath = $dest) =~ s{^/}{};
		push(@exclude, &quote_web_redirect_path_re($destpath).
			       '(?:/|$)');
		}
	$re = '^/(?!'.join('|', @exclude).')';
	}
else {
	$re = '^'.&quote_web_redirect_path_re($matchpath);
	$re .= '/' if ($trailingslash);
	if (index($dest, $pathbase.'/') == 0) {
		my $destpath = substr($dest, length($pathbase)+1);
		$re .= ($trailingslash ? '(?!' : '(?!/').
		       &quote_web_redirect_path_re($destpath).
		       '(?:/|$))';
		}
	}

if ($exact) {
	# The empty group identifies alias rules that do not need a path capture.
	$re .= '(?:)$';
	}
elsif ($regexp) {
	# Keep the same marker on aliases that intentionally discard sub-paths.
	$re .= $path eq '/' || $trailingslash ? '.*(?:)$' :
		'(?:/.*)?(?:)$';
	}
else {
	$re .= $path eq '/' ? '(.*)$' :
	       $trailingslash ? '(.*)$' : '(?:/(.*))?$';
	}

my $replacement;
if ($regexp || $exact) {
	$replacement = $dest;
	$replacement .= '/' if ($dest ne '/' && $destslash);
	}
else {
	$replacement = ($dest eq '/' ? '' : $dest).'/'.'$1';
	}
return ($re, $replacement);
}

# parse_web_alias_rewrite(&rewrite)
# Parses only the exact rule shape emitted by make_web_alias_rewrite.
sub parse_web_alias_rewrite
{
my ($r) = @_;
return undef if (!$r->{'words'}->[2] ||
		 $r->{'words'}->[2] ne 'break' ||
		 $r->{'words'}->[1] !~ m{^/});

my $dest = $r->{'words'}->[1];
my $keepsubpaths = $dest =~ s{/\$1\z}{};
$dest = '/' if ($keepsubpaths && $dest eq '');
my $pathre = $r->{'words'}->[0];
my $path;
my ($regexp, $exact);

# The root form always starts with the well-known exclusion.
if ($pathre =~ m{^\^/\(\?!\\\.well-known\(\?:/\|\$\)}) {
	$path = '/';
	if (!$keepsubpaths) {
		if ($pathre =~ /\.\*\(\?:\)\$\z/) {
			$regexp = 1;
			}
		elsif ($pathre =~ /\(\?:\)\$\z/) {
			$exact = 1;
			}
		else {
			return undef;
			}
		}
	}
else {
	my $quoted = $pathre;
	my $trailingslash;
	if ($keepsubpaths) {
		if (!($quoted =~ s/\(\?:\/\(\.\*\)\)\?\$\z//)) {
			$quoted =~ s/\(\.\*\)\$\z// || return undef;
			$trailingslash = 1;
			}
		}
	elsif ($quoted =~ s/\(\?:\/\.\*\)\?\(\?:\)\$\z//) {
		$regexp = 1;
		}
	elsif ($quoted =~ s/\.\*\(\?:\)\$\z//) {
		$regexp = 1;
		$trailingslash = 1;
		}
	elsif ($quoted =~ s/\(\?:\)\$\z//) {
		$exact = 1;
		}
	else {
		return undef;
		}
	$quoted =~ s/(?<!\\)\(\?!.*\)\z//;
	$trailingslash = $quoted =~ m{/$} if ($exact);
	$quoted =~ s/^\^// || return undef;
	$path = &unquote_web_redirect_path_re($quoted);
	return undef if (!defined($path) || $path !~ m{^/});
	$path .= '/' if ($trailingslash && $path !~ m{/$});
	}
$dest .= '/' if ($keepsubpaths &&
			($path eq '/' || $path =~ m{/$}) &&
			$dest ne '/' && $dest !~ m{/$});

# Regenerate the rule to ensure that an unrelated custom rewrite was not
# mistaken for one of Virtualmin's aliases.
my ($expected_re, $expected_dest) =
	&make_web_alias_rewrite($path, $dest, $regexp, $exact);
return undef if ($pathre ne $expected_re ||
		 $r->{'words'}->[1] ne $expected_dest);
return { 'path' => $path,
	 'dest' => $dest,
	 'regexp' => $regexp,
	 'exact' => $exact,
	 'object' => $r,
	 '_alias' => 1 };
}

# find_web_alias_container(&server, [root-only])
# Returns the first top-level rewrite or if block containing one of the
# aliases generated above. Redirects must be inserted before this object,
# because an alias using break stops later server-level rewrite processing.
sub find_web_alias_container
{
my ($server, $rootonly) = @_;
foreach my $member (@{$server->{'members'}}) {
	my $rewrite;
	if ($member->{'name'} eq 'rewrite') {
		$rewrite = $member;
		}
	elsif ($member->{'name'} eq 'if') {
		($rewrite) = &nginx::find('rewrite', $member);
		}
	my $alias = $rewrite && &parse_web_alias_rewrite($rewrite);
	return $member if ($alias && (!$rootonly || $alias->{'path'} eq '/'));
	}
return undef;
}

# feature_list_web_redirects(&domain)
# Finds redirects from rewrite directives in the Nginx config
sub feature_list_web_redirects
{
my ($d) = @_;
my $server = &find_domain_server($d);
return () if (!$server);
my @rv;
my $phd = &virtual_server::public_html_dir($d);
my @rewrites = &nginx::find("rewrite", $server);
foreach my $i (&nginx::find("if", $server)) {
	my @w = @{$i->{'words'}};
	next if (!$i->{'type'} || @{$i->{'members'}} != 1);
	if ($w[0] eq "\$scheme" && $w[1] eq "=" &&
	    ($w[2] eq "http" || $w[2] eq "https")) {
		# May contain relevant rewrites
		my ($r) = &nginx::find("rewrite", $i);
		next if (!$r);
		$r->{'_scheme'} = $w[2];
		$r->{'_if'} = $i;
		push(@rewrites, $r);
		}
	elsif ($w[0] eq "\$host" &&
	       ($w[1] eq '=' || $w[1] eq '~' || $w[1] eq '~*') &&
	       $i->{'members'}->[0]->{'name'} eq 'return') {
		# Host-based redirect
		my $ret = $i->{'members'}->[0];
		my @rw = @{$ret->{'words'}};
		next if (@rw < 2);
		my $url = $rw[1];
		my $stripquery = 0;
		if (!($url =~ s/\$request_uri\z//)) {
			if ($url =~ s/\$uri\z//) {
				$stripquery = 1;
				}
			}
		$url .= '/' if ($url !~ m{://[^/]+/});
		my $host = $w[2];
		my $hostre = $w[1] eq '=' ? 0 : 1;
		if ($hostre && $host =~ /^\^(.*)\$\z/) {
			$host = $1;
			}
		push(@rv, { 'path'       => '/',
			    'dest'       => $url,
			    'host'       => $host,
			    'hostregexp' => $hostre,
			    'code'       => $rw[0],
			    'http'       => 1,
			    'https'      => 1,
			    'alias'      => 0,
			    'object'     => $ret,
			    'stripquery' => $stripquery,
			    'ifobject'   => $i,
			    'id'         => 'redirect_/_'.$host });
		}
	}
foreach my $r (@rewrites) {
	my $redirect = &parse_web_alias_rewrite($r);
	my $pathre = $r->{'words'}->[0];
	if (!$redirect && $r->{'words'}->[2] &&
	    $r->{'words'}->[2] =~ /break|redirect|permanent/ &&
	    $r->{'words'}->[0] !~ /\^\/\(\?\!\\?\.well\-known\)/) {
		# Regular redirect. Strip our known suffix first; what remains
		# must be a literal path generated by quote_web_redirect_path_re.
		my $match;
		if ($pathre =~ s/\(\.\*\?\)\(\?:\[\^\/\]\*\\\.\[\^\/\]\*\)\?\$\z//) {
			$match = 'stripfile';
			}
		elsif ($pathre =~ s/\(\.\*\)\z//) {
			$match = 'subpaths';
			}
		elsif ($pathre =~ s/\$\z//) {
			$match = 'exact';
			}
		if ($pathre =~ s/^\^//) {
			my $path = &unquote_web_redirect_path_re($pathre);
			if (defined($path) && $path =~ /^\//) {
				$redirect = { 'path' => $path,
					      'dest' => $r->{'words'}->[1],
					      'object' => $r,
					    };
				# A trailing ? on an nginx replacement drops
				# the original request query string.
				if ($redirect->{'dest'} =~ s/\?$//) {
					$redirect->{'stripquery'} = 1;
					}
				if ($match && $match ne 'exact') {
					# Destinations with $1 keep the matched
					# sub-path; otherwise sub-paths are ignored.
					if ($redirect->{'dest'} =~ /\$1(?:[?#].*)?\z/) {
						$redirect->{'dest'} =
							&remove_web_redirect_subpath(
								$redirect->{'dest'});
						$redirect->{'stripfile'} = 1
							if ($match eq 'stripfile');
						}
					else {
						$redirect->{'regexp'} = 1;
						}
					}
				elsif ($match && $match eq 'exact') {
					$redirect->{'exact'} = 1;
					}
				}
			}
		if ($redirect) {
			my $m = $r->{'words'}->[2];
			$redirect->{'code'} = $m eq 'permanent' ? 301 :
					      $m eq 'redirect' ? 302 :
					      $m eq 'break' ? 302 : undef;
			}
		}
	elsif ($r->{'words'}->[0] =~ /(\^\/\(\?\!\\?\.well\-known\))(\$)?/) {
		# Special case for / which excludes .well-known, in either the
		# older unescaped or the current escaped dot form
		$redirect = { 'path' => $1,
			      'dest' => $r->{'words'}->[1],
			      'object' => $r,
			    };
		if ($2) {
			$redirect->{'exact'} = 1;
			}
		else {
			$redirect->{'regexp'} = 1;
			}
		}
	if ($redirect) {
		my $parsed_alias = delete($redirect->{'_alias'});
		if ($r->{'words'}->[1] =~ /^(http|https):/) {
			# Redirect to a specific URL
			$redirect->{'dest'} = &replace_apache_vars(
						$redirect->{'dest'}, 0);
			$redirect->{'alias'} = 0;
			}
		elsif ($parsed_alias) {
			# Internal URI generated for a directory alias
			$redirect->{'dest'} = $phd.$redirect->{'dest'};
			$redirect->{'alias'} = 1;
			delete($redirect->{'code'});
			}
		elsif ($r->{'words'}->[2] eq 'break' &&
		       $redirect->{'dest'} =~ /^\Q$phd\E(?:\/|$)/) {
			# Legacy directory aliases used an absolute filesystem path
			# directly as the rewrite replacement.
			$redirect->{'alias'} = 1;
			delete($redirect->{'code'});
			}
		elsif ($r->{'words'}->[2] eq 'permanent' ||
		       $r->{'words'}->[2] eq 'redirect' ||
		       $r->{'words'}->[2] eq 'break') {
			# Redirect to a URL path, which is taken as relative
			# to the original URL
			$redirect->{'alias'} = 0;
			}
		else {
			# Rewrite to a new directory path
			$redirect->{'dest'} = $phd.$redirect->{'dest'};
			$redirect->{'alias'} = 1;
			}
		if ($r->{'_scheme'}) {
			$redirect->{$r->{'_scheme'}} = 1;
			$redirect->{'ifobject'} = $r->{'_if'};
			}
		else {
			$redirect->{'http'} = $redirect->{'https'} = 1;
			}
		$redirect->{'id'} = ($redirect->{'alias'} ? 'alias_' : 'redirect_').$redirect->{'path'};
		push(@rv, $redirect);
		}
	}
return @rv;
}

# feature_create_web_redirect(&domain, &redirect)
# Add a redirect using a rewrite directive
sub feature_create_web_redirect
{
my ($d, $redirect) = @_;
my $phd = &virtual_server::public_html_dir($d);
my $dest = $redirect->{'dest'};
if ($redirect->{'alias'}) {
	# A directory alias destination is a filesystem path, while an Nginx
	# rewrite replacement is a URI. Convert destinations below the domain's
	# document root to the corresponding internal URI.
	$dest =~ s/^\Q$phd\E(?=\/|$)// ||
		return &text('redirect_ephd', $phd);
	$dest = '/' if ($dest eq '');
	}
elsif ($dest =~ /^(http|https|\$scheme):/) {
	$dest = &replace_apache_vars($dest, 1);
	}

# Host-based redirect
if ($redirect->{'host'}) {
	my $op  = $redirect->{'hostregexp'} ? '~*' : '=';
	my $val = $redirect->{'hostregexp'}
			? '^'.$redirect->{'host'}.'$'
			: $redirect->{'host'};
	if ($redirect->{'stripfile'}) {
		return "Filename redirect option cannot be used with ".
		       "hostname filters on Nginx websites";
		}
	# Host redirects use return and apply to the whole request URI, so
	# only query stripping maps cleanly onto nginx's built-in variables.
	my $ret_url = $dest;
	$ret_url =~ s{/+\z}{};
	$ret_url .= $redirect->{'stripquery'} ? '$uri' : '$request_uri';
	my $code = $redirect->{'code'} || 302;
	my $i = { 'name' => 'if',
		  'type' => 1,
		  'members' => [ { 'name'  => 'return',
				   'words' => [ $code, $ret_url ] } ],
		  'words' => [ '$host', $op, $val ] };
	my $server = &find_lock_domain_server($d);
	return &text('redirect_efind', $d->{'dom'}) if (!$server);
	foreach my $existing (&nginx::find("if", $server)) {
		my @ew = @{$existing->{'words'}};
		if (@ew == 3 && $ew[0] eq '$host' &&
		    $ew[1] eq $op && $ew[2] eq $val) {
			&nginx::save_directive($server, [ $existing ], [ ]);
			last;
			}
		}
	my $before = &find_web_alias_container($server);
	&nginx::save_directive($server, [ ], [ $i ], $before);
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&virtual_server::register_post_action(\&print_apply_nginx);
	return undef;
	}

# Nginx rewrite rules take PCRE regexes. Directory aliases need a specialized
# internal rule that avoids recursive rewrites. Redirect paths are quoted
# literally, then their capture or exact suffix is appended below.
my $re;
if ($redirect->{'alias'}) {
	($re, $dest) = &make_web_alias_rewrite(
		$redirect->{'path'}, $dest,
		$redirect->{'regexp'}, $redirect->{'exact'});
	}
else {
	$re = $redirect->{'path'};
	if ($re !~ /\^\/\(\?\!\\?\.well\-known\)/) {
		$re = '^'.&quote_web_redirect_path_re($re);
		}
	}
my @c = !$redirect->{'code'} && $redirect->{'alias'} ? ( 'break' ) :
	!$redirect->{'code'} && !$redirect->{'alias'} ? ( 'redirect' ) :
	$redirect->{'code'} eq '301' ? ( 'permanent' ) :
	$redirect->{'code'} eq '302' ? ( 'redirect' ) : ( 'break' );
my $r = { 'name' => 'rewrite',
	  'words' => [ $re, $dest, @c ],
	};
if (!$redirect->{'alias'} &&
    $re !~ /\^\/\(\?\!\\?\.well\-known\)/) {
	if ($redirect->{'regexp'}) {
		# All sub-directories go to same dest path
		$r->{'words'}->[0] .= "(.*)";
		}
	elsif ($redirect->{'exact'}) {
		# Redirect only the specific path
		$r->{'words'}->[0] .= "\$";
		}
	elsif ($redirect->{'stripfile'}) {
		# Redirect sub-directory to same sub-dir on dest, but
		# strip a file-like final path segment
		$r->{'words'}->[0] .=
			"(.*?)(?:[^/]*\\.[^/]*)?\$";
		$r->{'words'}->[1] =
			&append_web_redirect_subpath($r->{'words'}->[1], "\$1");
		}
	else {
		# Redirect sub-directory to same sub-dir on dest
		$r->{'words'}->[0] .= "(.*)";
		$r->{'words'}->[1] =
			&append_web_redirect_subpath($r->{'words'}->[1], "\$1");
		}
	}
# In nginx rewrite replacements, a trailing ? discards the original args.
if ($redirect->{'stripquery'} && !$redirect->{'alias'}) {
	$r->{'words'}->[1] .= "?";
	}
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
if ($redirect->{'alias'}) {
	# try_files can clear $fastcgi_path_info. Do not pass an empty PATH_INFO
	# value to PHP, so applications can fall back to REQUEST_URI.
	my @params = &nginx::find("fastcgi_param", $server);
	my $changed;
	foreach my $param (@params) {
		if ($param->{'words'}->[0] eq 'PATH_INFO' &&
		    $param->{'words'}->[1] eq '$fastcgi_path_info' &&
		    (!defined($param->{'words'}->[2]) ||
		     $param->{'words'}->[2] ne 'if_not_empty')) {
			$param->{'words'}->[2] = 'if_not_empty';
			$changed++;
			}
		}
	&nginx::save_directive($server, "fastcgi_param", \@params)
		if ($changed);
	}
my $before = !$redirect->{'alias'} ?
	&find_web_alias_container($server) :
	$redirect->{'path'} ne '/' ?
	&find_web_alias_container($server, 1) : undef;
if ($redirect->{'http'} && $redirect->{'https'}) {
	# Can just go at top level
	&nginx::save_directive($server, [ ], [ $r ], $before);
	}
else {
	# Put under an 'if' statement
	my $s = $redirect->{'http'} ? 'http' : 'https';
	my $i = { 'name' => 'if',
		  'type' => 1,
		  'members' => [ $r ],
		  'words' => [ '$scheme', '=', $s ] }; 
	&nginx::save_directive($server, [ ], [ $i ], $before);
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_delete_web_redirect(&domain, &redirect)
# Remove a redirect using a rewrite directive
sub feature_delete_web_redirect
{
my ($d, $redirect) = @_;
return $text{'redirect_eobj'} if (!$redirect->{'object'});
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
# Listed redirects contain directive objects from before the lock.
my ($current) = grep { $_->{'id'} eq $redirect->{'id'} &&
		      $_->{'http'} == $redirect->{'http'} &&
		      $_->{'https'} == $redirect->{'https'} }
	&feature_list_web_redirects($d);
if (!$current) {
	&nginx::unlock_all_config_files();
	return $text{'redirect_eobj'};
	}
$redirect = $current;
if ($redirect->{'ifobject'}) {
	&nginx::save_directive($server, [ $redirect->{'ifobject'} ], [ ]);
	}
else {
	&nginx::save_directive($server, [ $redirect->{'object'} ], [ ]);
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

sub feature_supports_web_balancers
{
return 2;	# Supports multiple backends
}

# feature_list_web_balancers(&domain)
# Finds location blocks that just have a proxy_pass in them
sub feature_list_web_balancers
{
my ($d) = @_;
my $server = &find_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
my @rv;
my @locations = &nginx::find("location", $server);
my $conf = &nginx::get_config();
my $http = &nginx::find("http", $conf);
my %upstreams = map { $_->{'words'}->[0], $_ } &nginx::find("upstream", $http);
foreach my $l (@locations) {
	my $path = &web_balancer_location_path($l);
	next if (!defined($path));
	my $pp = &nginx::find_value("proxy_pass", $l);
	next if (!$pp && @{$l->{'members'}});
	my $b = { 'path' => $path,
		  'location' => $l };
	if (!$pp) {
		# No URL, so proxying disabled
		$b->{'none'} = 1;
		}
	elsif ($pp =~ /^http:\/\/([^\/]+)$/ && $upstreams{$1}) {
		# Mapped to an upstream block, with multiple URLs
		$b->{'balancer'} = $1;
		my $u = $upstreams{$1};
		$b->{'urls'} = [ map { &upstream_to_url($_) }
				     &nginx::find_value("server", $u) ];
		$b->{'upstream'} = $u;
		}
	else {
		# Just one URL
		$b->{'urls'} = [ $pp ];
		}
	foreach my $u (@{$b->{'urls'}}) {
		if ($u =~ /^http:\/\/unix:(.*)$/) {
			$u = "unix:".$1."|http://127.0.0.1";
			}
		}
	push(@rv, $b);
	}
return @rv;
}

# feature_create_web_balancer(&domain, &balancer)
# Create a location block for proxying to some URLs
sub feature_create_web_balancer
{
my ($d, $balancer) = @_;
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
my ($clash) = grep {
	my $path = &web_balancer_location_path($_);
	defined($path) && $path eq $balancer->{'path'}
	} &nginx::find("location", $server);
if ($clash) {
	&nginx::unlock_all_config_files();
	return &text('redirect_eclash', $balancer->{'path'});
	}
my @urls = $balancer->{'none'} ? ( ) : @{$balancer->{'urls'}};
my $url;
foreach my $u (@urls) {
	if ($u =~ /^unix:(\/[^\|]*)/) {
		$u = "http://unix:".$1;
		}
	}
# Reject invalid backends before changing the Nginx configuration.
my $err = &validate_balancer_urls(@urls);
if ($err) {
	&nginx::unlock_all_config_files();
	return $err;
	}
if (@urls > 1) {
	$balancer->{'balancer'} ||= 'virtualmin_'.time().'_'.$$;
	$url = 'http://'.$balancer->{'balancer'};
	my $conf = &nginx::get_config();
	my $http = &nginx::find("http", $conf);
	my ($clash) = grep { $_->{'words'}->[0] eq $balancer->{'balancer'} }
			   &nginx::find("upstream", $http);
	if ($clash) {
		&nginx::unlock_all_config_files();
		return &text('redirect_eupstream', $balancer->{'balancer'});
		}
	my $u = { 'name' => 'upstream',
		  'words' => [ $balancer->{'balancer'} ],
		  'type' => 1,
		  'members' => [
			map { { 'name' => 'server',
				'words' => [ &url_to_upstream($_) ] } } @urls,
		  	]
		};
	$balancer->{'upstream'} = $u;
	&nginx::save_directive($http, [ ], [ $u ]);
	}
elsif (!$balancer->{'none'}) {
	$url = $urls[0];
	}
my $l = { 'name' => 'location',
	  'words' => &web_balancer_location_words(
		$balancer->{'path'}, $balancer->{'none'}),
	  'type' => 1,
	  'members' => [ ],
        };
if ($url) {
	# Add rewrites to make URL sent to the proxy not include the original
	# path, like Apache does. Also fix up redirects
	my $p = $balancer->{'path'};
	if ($p ne '/') {
		$p =~ s/\/$//;
		}
	push(@{$l->{'members'}},
	     { 'name' => 'proxy_pass',
	       'words' => [ $url ],
	     },
	    );
	# Add directives to proxy websockets 
	push(@{$l->{'members'}},
	     { 'name' => 'proxy_http_version',
	       'words' => [ '1.1' ], },
	     { 'name' => 'proxy_set_header',
	       'words' => [ 'Upgrade', '$http_upgrade' ], },
	     { 'name' => 'proxy_set_header',
	       'words' => [ 'Connection', 'Upgrade' ], },
	     { 'name' => 'proxy_set_header',
	       'words' => [ 'Host', '$host' ], },
	     { 'name' => 'proxy_set_header',
	       'words' => [ 'X-Forwarded-Proto', '$scheme' ], },
	    );
	}
$balancer->{'location'} = $l;
my $before = &find_before_location($server, $balancer->{'path'});
&nginx::save_directive($server, [ ], [ $l ], $before);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_delete_web_balancer(&domain, &balancer)
# Deletes the location block for a proxy, and the balancer if created by
# Virtualmin
sub feature_delete_web_balancer
{
my ($d, $balancer) = @_;
return $text{'redirect_eobj2'} if (!$balancer->{'location'});
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
# Re-read the selected location and upstream while holding the lock.
my ($current) = grep { $_->{'path'} eq $balancer->{'path'} }
	&feature_list_web_balancers($d);
if (!$current) {
	&nginx::unlock_all_config_files();
	return $text{'redirect_eobj2'};
	}
$balancer = $current;
my $pp = &nginx::find_value("proxy_pass", $balancer->{'location'});
if ($balancer->{'upstream'}) {
	# Has associated upstream block .. check for other users
	my $conf = &nginx::get_config();
	my $http = &nginx::find("http", $conf);
	my @pps = &nginx::find_recursive("proxy_pass", $http);
	my @users = grep { $_->{'words'}->[0] =~
			   /^http:\/\/\Q$balancer->{'balancer'}\E/ } @pps;
	if (@users <= 1) {
		&nginx::save_directive($http, [ $balancer->{'upstream'} ], [ ]);
		}
	}
&nginx::save_directive($server, [ $balancer->{'location'} ], [ ]);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_modify_web_balancer(&domain, &balancer, &old-balancer)
# Change the path or URLs of a proxy
sub feature_modify_web_balancer
{
my ($d, $balancer, $oldbalancer) = @_;
return $text{'redirect_eobj2'} if (!$oldbalancer->{'location'});
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
# Re-read the selected location and upstream while holding the lock.
my ($current) = grep { $_->{'path'} eq $oldbalancer->{'path'} }
	&feature_list_web_balancers($d);
if (!$current) {
	&nginx::unlock_all_config_files();
	return $text{'redirect_eobj2'};
	}
$oldbalancer = $current;
my $l = $oldbalancer->{'location'};
my $u = $oldbalancer->{'upstream'};
my @urls = $balancer->{'none'} ? ( ) : @{$balancer->{'urls'}};
foreach my $u (@urls) {
	if ($u =~ /^unix:(\/[^\|]*)/) {
		$u = "http://unix:".$1;
		}
	}
# Reject invalid backends before changing the Nginx configuration.
my $err = &validate_balancer_urls(@urls);
if ($err) {
	&nginx::unlock_all_config_files();
	return $err;
	}
my $location_words = &web_balancer_location_words(
	$balancer->{'path'}, $balancer->{'none'});
if (join("\0", @{$l->{'words'} || []}) ne join("\0", @$location_words)) {
	# Update the path and promote legacy proxy locations to regex-protected ones.
	$l->{'words'} = $location_words;
	&nginx::save_directive($server, [ $l ], [ $l ]);
	}
my $url;
if ($u) {
	# Change URLs in upstream block
	&nginx::save_directive($u, "server", [ map { &url_to_upstream($_) } @urls ]);
	$url = "http://".$oldbalancer->{'balancer'};
	}
elsif (@urls > 1) {
	# Need to add an upstream block
	&error("Converting a proxy to a balancer can never happen!");
	}
else {
	# Just change one URL
	&nginx::save_directive($l, "proxy_pass", \@urls);
	$url = @urls ? $urls[0] : undef;
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

sub feature_supports_webmail_redirect
{
return 1;	# Can be setup using Nginx rewrites
}

# feature_add_web_webmail_redirect(&domain, &tmpl)
# Add server names for webmail and admin, and rewrite rules to redirect to
# Webmin and Usermin
sub feature_add_web_webmail_redirect
{
my ($d, $tmpl) = @_;
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
foreach my $r ('webmail', 'admin') {
	next if (!$tmpl->{'web_'.$r});

	# Work out the URL to redirect to
	my $url = $tmpl->{'web_'.$r.'dom'};
	if ($url) {
		# Sub in any template
		$url = &virtual_server::substitute_domain_template($url, $d);
		}
	else {
		# Work out URL
		my ($port, $proto);
		if ($r eq 'webmail') {
			# From Usermin
			if (&foreign_installed("usermin")) {
				&foreign_require("usermin", "usermin-lib.pl");
				my %miniserv;
				&usermin::get_usermin_miniserv_config(
					\%miniserv);
				$proto = $miniserv{'ssl'} ? 'https' : 'http';
				$port = $miniserv{'port'};
				}
			# Fall back to standard defaults
			$proto ||= "http";
			$port ||= 20000;
			}
		else {
			# From Webmin
			($port, $proto) = &virtual_server::get_miniserv_port_proto();
			}
		$url = "$proto://$d->{'dom'}:$port/";
		}

	# Update server_name
	my $obj = &nginx::find("server_name", $server);
	my $rhost = $r.".".$d->{'dom'};
	if (&indexof($rhost, @{$obj->{'words'}}) < 0) {
		push(@{$obj->{'words'}}, $rhost);
		&nginx::save_directive($server, "server_name", [ $obj ]);
		}

	# Add rewrite directive, inside if block; Nginx runs server-level
	# rewrites before location matching, so exclude ACME challenge paths
	&nginx::save_directive($server, [ ], [
		{ 'name' => 'if',
		  'type' => 2,
		  'words' => [ '$host', '=', $rhost ],
		  'members' => [
			{ 'name' => 'rewrite',
			  'words' => [ '^/(?!\.well-known(?:/|$))(.*)$',
				       $url.'$1', 'redirect' ],
			},
			]
		},
		]);
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_remove_web_webmail_redirect(&domain)
# Delete the additional server names and rewrite rules
sub feature_remove_web_webmail_redirect
{
my ($d) = @_;
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
foreach my $r ('webmail', 'admin') {
	# Update server_name
	my $obj = &nginx::find("server_name", $server);
	my $rhost = $r.".".$d->{'dom'};
	my $idx = &indexof($rhost, @{$obj->{'words'}});
	if ($idx >= 0) {
		splice(@{$obj->{'words'}}, $idx, 1);
		&nginx::save_directive($server, "server_name", [ $obj ]);
		}

	# Remove if block for the rewrite
	my @ifs = &nginx::find("if", $server);
	foreach my $i (@ifs) {
		if ($i->{'words'}->[0] eq '$host' &&
		    $i->{'words'}->[1] eq '=' &&
		    $i->{'words'}->[2] eq $rhost) {
			&nginx::save_directive($server, [ $i ], [ ]);
			}
		}
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_get_web_webmail_redirect(&domain)
# Check if the webmail and admin server_names are in place
sub feature_get_web_webmail_redirect
{
my ($d) = @_;
my $server = &find_domain_server($d);
return 0 if (!$server);
my $obj = &nginx::find("server_name", $server);
my @rv;
foreach my $r ("webmail", "admin") {
	my $rhost = $r.".".$d->{'dom'};
	push(@rv, $rhost) if (&indexof($rhost, @{$obj->{'words'}}) >= 0);
	}
return @rv;
}

sub feature_supports_web_default
{
return 1;	# Websites can be made the default
}

# feature_set_web_default(&domain)
# Make this domain's site the default by adding it's IP to server_name
sub feature_set_web_default
{
my ($d) = @_;
my $server = &find_lock_domain_server($d);
return &text('redirect_efind', $d->{'dom'}) if (!$server);
my $conf = &nginx::get_config();
my $http = &nginx::find("http", $conf);

# Add default_server to listen directives for this server
my $def = &nginx::get_default_server_param();
my @listen = &nginx::find("listen", $server);
foreach my $l (@listen) {
	if (&indexof($def, @{$l->{'words'}}) < 0) {
		push(@{$l->{'words'}}, $def);
		}
	}
my $first_lip = $listen[0]->{'words'}->[0];
$first_lip =~ s/(^|:)\d+$//;
&nginx::save_directive($server, "listen", \@listen);

# Remove default_server from listen directive for other servers on the IP
foreach my $os (&nginx::find("server", $http)) {
	next if ($os eq $server);
	my @listen = &nginx::find("listen", $os);
	my $changed = 0;
	foreach my $l (@listen) {
		my $lip = $l->{'words'}->[0];
		$lip =~ s/(^|:)\d+$//;
		next if ($lip ne $first_lip);
		my $idx = &indexof($def, @{$l->{'words'}});
		if ($idx >= 0) {
			splice(@{$l->{'words'}}, $idx, 1);
			$changed++;
			}
		}
	&nginx::save_directive($os, "listen", \@listen) if ($changed);
	}
&normalize_http3_reuseport();

# Remove IP from server_name for all servers, as we don't do that anymore
if ($d->{'ip'}) {
	foreach my $os (&nginx::find("server", $http)) {
		my $obj = &nginx::find("server_name", $os);
		my $idx = &indexof($d->{'ip'}, @{$obj->{'words'}});
		if ($idx >= 0) {
			splice(@{$obj->{'words'}}, $idx, 1);
			&nginx::save_directive($os, "server_name", [ $obj ]);
			}
		}
	}

&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_is_web_default(&domain)
# Returns 1 if this domain's Nginx server is the default
sub feature_is_web_default
{
my ($d) = @_;
my $server = &find_domain_server($d);
return 0 if (!$server);

# Does listen contain default_server?
my $listen = &nginx::find("listen", $server);
return 0 if (!$listen);
my $def = &nginx::get_default_server_param();
return 1 if (&indexof($def, @{$listen->{'words'}}) >= 0);

if ($d->{'ip'}) {
	# Fall back to check for IP server_name, even though
	# this is obsolete
	my $obj = &nginx::find("server_name", $server);
	return &indexof($d->{'ip'}, @{$obj->{'words'}}) >= 0 ? 1 : 0;
	}

return 0;
}

# feature_save_web_passphrase(&domain)
# Not possible with Nginx
sub feature_save_web_passphrase
{
my ($d) = @_;
if ($d->{'ssl_pass'}) {
	&error($text{'feat_epassphrase'});
	}
}

# feature_get_web_ssl_file(&domain, mode)
# Return the SSL cert or key file in the Nginx config
sub feature_get_web_ssl_file
{
my ($d, $mode) = @_;
my $server = &find_domain_server($d);
return undef if (!$server);
if ($mode eq 'cert') {
	my $rv = &nginx::find_value("ssl_certificate", $server);
	if ($rv eq $d->{'ssl_combined'} && $d->{'ssl_cert'}) {
		# The Nginx directive points to the combined file, but the
		# cert-only file is what we really want to return
		return $d->{'ssl_cert'};
		}
	return $rv;
	}
elsif ($mode eq 'key') {
	return &nginx::find_value("ssl_certificate_key", $server);
	}
elsif ($mode eq 'ca') {
	# Always appeneded to the cert file
	return $d->{'ssl_chain'};
	}
return undef;
}

# feature_save_web_ssl_file(&domain, mode, file)
# Set the SSL cert or key file in the Nginx config
sub feature_save_web_ssl_file
{
my ($d, $mode, $file) = @_;
my $server = &find_lock_domain_server($d);
return &text('feat_efind', $d->{'dom'}) if (!$server);
if ($mode eq 'cert') {
	&nginx::save_directive($server, "ssl_certificate",
			$file ? [ $file ] : [ ]);
	}
elsif ($mode eq 'key') {
	&nginx::save_directive($server, "ssl_certificate_key",
			$file ? [ $file ] : [ ]);
	}
elsif ($mode eq 'ca') {
	# Nginx needs cert and CA in the same file!
	$d->{'ssl_chain'} = $file;
	if ($file) {
		# Always re-sync here because linkage may have changed
		&virtual_server::sync_combined_ssl_cert($d);
		&nginx::save_directive($server, "ssl_certificate", [ $d->{'ssl_combined'} ]);
		}
	else {
		&virtual_server::sync_combined_ssl_cert($d)
			if ($d->{'ssl_cert'} && $d->{'ssl_key'});
		# Revert to just the cert file
		&nginx::save_directive($server, "ssl_certificate", [ $d->{'ssl_cert'} ]);
		}
	}
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_backup(&domain, file, &opts, homeformat?, incremental?, as-owner,
# 		 &all-opts)
# Backup this domain's Nginx directives to a file
sub feature_backup
{
my ($d, $file, $opts, $homefmt, $increment, $asd, $allopts) = @_;
return 1 if ($d->{'alias'});

# Write config directives from the server block to a file
&$virtual_server::first_print($text{'feat_backup'});
&nginx::lock_all_config_files();
my $server = &find_domain_server($d);
if (!$server) {
	&nginx::unlock_all_config_files();
	&$virtual_server::second_print(
		&text('feat_efind', $d->{'dom'}));
	return 0;
	}
my $lref = &read_file_lines($server->{'file'}, 1);
my $fh = "BACKUP";
&virtual_server::open_tempfile_as_domain_user($d, $fh, ">$file");
my %adoms = map { $_->{'dom'}, 1 }
		&virtual_server::get_domain_by("alias", $d->{'id'});
foreach my $l (@$lref[($server->{'line'}+1) .. ($server->{'eline'}-1)]) {
	$l = &fix_server_name_line($l, \%adoms);
	&print_tempfile($fh, $l."\n") if ($l);
	}
&virtual_server::close_tempfile_as_domain_user($d, $fh);
my $addto = &nginx::get_add_to_file($d->{'dom'});
if ($addto &&
    $server->{'file'} eq $addto &&
    $config{'add_to'} && -d $config{'add_to'}) {
	# Domain has it's own file, so save it completely for use
	# when restoring
	&virtual_server::copy_write_as_domain_user(
		$d, $server->{'file'}, $file."_complete");
	my $clref = &virtual_server::read_file_lines_as_domain_user(
			$d, $file."_complete");
	foreach my $l (@$clref) {
		$l = &fix_server_name_line($l, \%adoms);
		}
	&virtual_server::flush_file_lines_as_domain_user($d, $file."_complete");
	}
&nginx::unlock_all_config_files();
&$virtual_server::second_print($virtual_server::text{'setup_done'});

# Save log files, if outside home
my $alog = &get_nginx_log($d, 0);
if ($alog && !&is_under_directory($d->{'home'}, $alog) &&
    !$allopts->{'dir'}->{'dirnologs'}) {
	&$virtual_server::first_print($text{'feat_backuplog'});
	&virtual_server::copy_write_as_domain_user($d, $alog, $file."_alog");
	my $elog = &get_nginx_log($d, 1);
	if ($elog && !&is_under_directory($d->{'home'}, $elog)) {
		&virtual_server::copy_write_as_domain_user(
			$d, $elog, $file."_elog");
		}
	&$virtual_server::second_print($virtual_server::text{'setup_done'});
	}

# Save SSL cert and key
my $cert = &feature_get_web_ssl_file($d, 'cert');
my $key = &feature_get_web_ssl_file($d, 'key');
my $ca = &feature_get_web_ssl_file($d, 'ca');
if ($cert) {
	&virtual_server::copy_write_as_domain_user($d, $cert, $file."_cert");
	}
if ($key) {
	&virtual_server::copy_write_as_domain_user($d, $key, $file."_key");
	}
if ($ca) {
	&virtual_server::copy_write_as_domain_user($d, $ca, $file."_ca");
	}

return 1;
}

# feature_restore(&domain, file, &opts, &all-opts, home-format, &old-domain)
# Re-created this domain's Nginx directives from a file
sub feature_restore
{
my ($d, $file, undef, undef, undef, $oldd) = @_;
return 1 if ($d->{'alias'});
# A website-only restore passes an empty backup record. It provides no old
# address to replace, even when the target already listens on its current IP.
$oldd = undef if ($oldd && !%$oldd);
my $need_restart = 0;

# Replace lines in the server block with those from the backup file
&$virtual_server::first_print($text{'feat_restore'});
&nginx::lock_all_config_files();
my $server = &find_domain_server($d);
if (!$server) {
	&nginx::unlock_all_config_files();
	&$virtual_server::second_print(
		&text('feat_efind', $d->{'dom'}));
	return 0;
	}
my $alog = &get_nginx_log($d, 0);
my $elog = &get_nginx_log($d, 1);
# Older domain records may only name the local TLS files in the live vhost.
my $cert = $d->{'ssl_cert'} || &feature_get_web_ssl_file($d, 'cert');
my $key = $d->{'ssl_key'} || &nginx::find_value("ssl_certificate_key", $server);
if ($server->{'file'} eq &nginx::get_add_to_file($d->{'dom'}) &&
    $config{'add_to'} && -d $config{'add_to'} &&
    -s $file."_complete") {
	# Domain is in its own file, and backup includes the whole file .. so
	# just copy it into place
	&copy_source_dest($file."_complete", $server->{'file'});
	}
else {
	# Just replace server block for this domain
	my $lref = &read_file_lines($server->{'file'});
	my $srclref = &read_file_lines($file, 1);
	splice(@$lref, $server->{'line'}+1,
	       $server->{'eline'}-$server->{'line'}-1,
	       @$srclref);
	&flush_file_lines($server->{'file'});
	}
&nginx::flush_config_cache();
$server = &find_domain_server($d);
if (!$server) {
	&nginx::unlock_all_config_files();
	&$virtual_server::second_print(
		&text('feat_erestorefind', $d->{'dom'}));
	return 0;
	}

# Put back old log file paths
&nginx::save_directive($server, "access_log", [ $alog ]) if ($alog);
&nginx::save_directive($server, "error_log", [ $elog ]) if ($elog);

# Remove old IP from server_name if changed, since it is no
# longer needed
my $old_ip = !$oldd ? "" : $oldd->{'ip'} ? $oldd->{'ip'} : "";
my $new_ip = $d->{'ip'} || "";
my $old_ip6 = !$oldd ? "" : $oldd->{'ip6'} ? $oldd->{'ip6'} : "";
my $new_ip6 = $d->{'ip6'} || "";
if ($old_ip && $old_ip ne $new_ip) {
	my $obj = &nginx::find("server_name", $server);
	my $idx = &indexof($old_ip, @{$obj->{'words'}});
	if ($idx >= 0) {
		splice(@{$obj->{'words'}}, $idx, 1);
		&nginx::save_directive($server, "server_name", [ $obj ]);
		}
	}

# Change IPv4 and v6 addresses in listen directive if changed
if ($oldd) {
	my $old_ip = $oldd->{'ip'} || "";
        my $new_ip = $d->{'ip'} || "";
	if ($old_ip ne $new_ip) {
		$need_restart += &update_listen_ips($d, $server, $old_ip, $new_ip);
		}
	my $old_ip6 = $oldd->{'ip6'} ? "[".$oldd->{'ip6'}."]" : "";
        my $new_ip6 = $d->{'ip6'} ? "[".$d->{'ip6'}."]" : "";
	if ($old_ip6 ne $new_ip6) {
		$need_restart += &update_listen_ips($d, $server, $old_ip6, $new_ip6);
		}
	}

# Fix up home directory if changed
if ($oldd && $d->{'home'} && $oldd->{'home'} &&
    $d->{'home'} ne $oldd->{'home'}) {
	&recursive_change_directives(
		$server, $oldd->{'home'}, $d->{'home'}, 0, 1);
	}

# Put back old port for PHP server
if ($oldd && $oldd->{'nginx_php_port'} ne $d->{'nginx_php_port'}) {
	my ($l) = grep { ($_->{'words'}->[1] eq '\.php$' ||
                      $_->{'words'}->[1] eq '\.php(/|$)') }
		       &nginx::find("location", $server);
	if ($l) {
		&nginx::save_directive($l, "fastcgi_pass",
			$oldd->{'nginx_php_port'} =~ /^\d+$/ ?
			    [ "127.0.0.1:".$oldd->{'nginx_php_port'} ] :
			    [ "unix:".$oldd->{'nginx_php_port'} ]);
		$d->{'nginx_php_port'} = $oldd->{'nginx_php_port'};
		}
	}

# Restore the backed-up CGI mode using this site's ID and Unix owner.
# A website-only backup may contain the handler without a domain record.
my ($cgi, $port) = &fcgiwrap_location($server);
my $new = &virtual_server::get_fcgiwrap_socket_file($d);
my $old = $d->{'nginx_fcgiwrap_port'};
my $saved;
if ($oldd) {
	$saved = $oldd->{'nginx_fcgiwrap_port'};
	}
elsif ($port && ($port eq $new ||
		 $port =~ m{^/run/virtualmin-fcgiwrap/\d+\.sock$} ||
		 $port =~ m{^/var/fcgiwrap/\d+\.sock/socket$})) {
	$saved = $port;
	}
my $cgierr;
if ($saved) {
	if (!$port || ($port ne $saved && $port ne $new)) {
		# A custom CGI handler belongs to the administrator.
		$cgierr = &text('feat_ecgihandler', $d->{'dom'});
		}
	else {
		# Never reload a restored handler pointing at a different site.
		&nginx::save_directive($cgi, "fastcgi_pass", [ "unix:$new" ])
			if ($port ne $new);
		my ($ok, $out) = &setup_fcgiwrap_server($d);
		$cgierr = $out if (!$ok);
		}
	}
elsif ($old) {
	# CGI was disabled in the backup. Remove the target's unused units.
	&delete_fcgiwrap_server($d);
	delete($d->{'nginx_fcgiwrap_port'});
	}

# Install both TLS files and their directives before any CGI migration reload.
&restore_nginx_ssl_files($d, $file, $server, $cert, $key);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
if ($saved && !$cgierr) {
	# A live legacy site still needs its old socket until the reload.
	if ($old && $old ne $new && !$d->{'wasmissing'}) {
		$cgierr = &reload_fcgiwrap_handlers();
		&virtual_server::delete_legacy_fcgiwrap_server(
			$d, $old, "/var/php-nginx") if (!$cgierr);
		}
	$d->{'nginx_fcgiwrap_port'} = $new if (!$cgierr);
	}
&virtual_server::register_post_action(
	\&print_apply_nginx, $need_restart);
&$virtual_server::second_print($cgierr || $virtual_server::text{'setup_done'});

# Correct system-specific entries in PHP config files
if ($oldd) {
	my $sock = &virtual_server::get_php_mysql_socket($d);
	my @fixes = (
	  [ "session.save_path", $oldd->{'home'}, $d->{'home'}, 1 ],
	  [ "upload_tmp_dir", $oldd->{'home'}, $d->{'home'}, 1 ],
	  );
	if ($sock ne 'none') {
		push(@fixes, [ "mysql.default_socket", undef, $sock ]);
		}
	&virtual_server::fix_php_ini_files($d, \@fixes);
	}

# Fix broken PHP extension_dir directives
&virtual_server::fix_php_extension_dir($d);

# Re-check HTML dirs
&virtual_server::find_html_cgi_dirs($d);

# Restart PHP server, in case php.ini got changed by the restore
&feature_restart_web_php($d);

# Restore log files
if (-r $file."_alog") {
	&$virtual_server::first_print($text{'feat_restorelog'});
	&copy_source_dest($file."_alog", $alog);
	&set_nginx_log_permissions($d, $alog);
	if (-r $file."_elog") {
		&copy_source_dest($file."_elog", $elog);
		&set_nginx_log_permissions($d, $elog);
		}
	&$virtual_server::second_print($virtual_server::text{'setup_done'});
	}

return $cgierr ? 0 : 1;
}

# restore_nginx_ssl_files(&domain, backup-file, &server, local-cert, local-key)
# Install the saved certificate and key at their destination and point the
# restored server at those files. Shared certificates stay with their owner.
sub restore_nginx_ssl_files
{
my ($d, $file, $server, $cert, $key) = @_;
return if (!$d->{'ssl_same'} && !-r $file."_cert" && !-r $file."_key" &&
	   !-r $file."_ca");
if (!$d->{'ssl_same'}) {
	# When restoring onto an HTTP site, allocate local certificate paths.
	$cert ||= &virtual_server::default_certificate_file($d, 'cert');
	$key ||= &virtual_server::default_certificate_file($d, 'key');
	my $ca = $d->{'ssl_chain'} ||
		 &virtual_server::default_certificate_file($d, 'ca');
	$d->{'ssl_cert'} = $cert;
	$d->{'ssl_key'} = $key;
	&virtual_server::create_ssl_certificate_directories($d);
	foreach my $pair ([ 'cert', $cert ], [ 'key', $key ], [ 'ca', $ca ]) {
		my ($type, $dest) = @$pair;
		my $src = $file."_".$type;
		next if (!-r $src);
		&lock_file($dest);
		&virtual_server::write_ssl_file_contents($d, $dest, $src);
		&unlock_file($dest);
		}
	# A restored leaf certificate may have a different chain, or none.
	if (-r $file."_ca" || -r $file."_cert") {
		$d->{'ssl_chain'} = -s $file."_ca" ? $ca : undef;
		}
	&virtual_server::refresh_ssl_cert_expiry($d);
	&virtual_server::sync_combined_ssl_cert($d);
	}

# Backups contain the first TLS pair. Preserve any additional pairs and
# leave HTTP-only server blocks without TLS directives.
$cert = $d->{'ssl_combined'} if ($d->{'ssl_chain'} && $d->{'ssl_combined'});
foreach my $pair ([ 'ssl_certificate', $cert ], [ 'ssl_certificate_key', $key ]) {
	my ($name, $path) = @$pair;
	my $dir = &nginx::find($name, $server);
	next if (!$dir || !$path || $dir->{'words'}->[0] eq $path);
	$dir->{'words'}->[0] = $path;
	&nginx::save_directive($server, [ $dir ], [ $dir ]);
	}
}

# feature_clone(&domain, &old-domain)
# Create a new Nginx virtualhost that copies from this one one
sub feature_clone
{
my ($d, $oldd) = @_;
&$virtual_server::first_print($text{'feat_clone'});
if ($d->{'alias'}) {
	# Nothing needs to be done, as the re-create as part of the cloning
	# will already have done everything
	&$virtual_server::second_print($text{'feat_clonealias'});
	return 1;
	}
&nginx::lock_all_config_files();
my $server = &find_domain_server($d);
if (!$server) {
	&nginx::unlock_all_config_files();
	&$virtual_server::second_print(&text('feat_efind', $d->{'dom'}));
	return 0;
	}
my $oldserver = &find_domain_server($d);
if (!$oldserver) {
	&nginx::unlock_all_config_files();
	&$virtual_server::second_print(&text('feat_efind', $oldd->{'dom'}));
	return 0;
	}

# Preserve some settings from the clone target
my $alog = &get_nginx_log($d, 0);
my $elog = &get_nginx_log($d, 1);
my $obj = &nginx::find("server_name", $server);

# Copy across all directives to the new server block, fixing the server_name
# so that it can be found
my $oldlref = &read_file_lines($oldserver->{'file'}, 1);
my $lref = &read_file_lines($server->{'file'});
my @lines = @$oldlref[$oldserver->{'line'}+1 .. $oldserver->{'eline'}-1];
foreach my $l (@lines) {
	if ($l =~ /^(\s*server_name\s+)/) {
		$l = $1.&nginx::join_words(@{$obj->{'words'}}).';';
		}
	}
splice(@$lref, $server->{'line'}+1, $server->{'eline'}-$server->{'line'}-1,
       @lines);
&flush_file_lines($server->{'file'});
&nginx::flush_config_cache();

# Re-get the new server block
$server = &find_domain_server($d);
if (!$server) {
	&nginx::unlock_all_config_files();
	&$virtual_server::second_print(&text('feat_eclonefind', $d->{'dom'}));
	return 0;
	}

# Put back old log file paths
&nginx::save_directive($server, "access_log", [ $alog ]) if ($alog);
&nginx::save_directive($server, "error_log", [ $elog ]) if ($elog);

# Fix home dir, which is incorrect in copied directives
&recursive_change_directives(
	$server, $oldd->{'home'}, $d->{'home'}, 0, 0, 0);
&recursive_change_directives(
	$server, $oldd->{'home'}.'/', $d->{'home'}.'/', 0, 1, 0);

# Fix domain ID
&recursive_change_directives(
	$server, $oldd->{'id'}, $d->{'id'}, 0, 0, 0);

# Fix domain name, which is incorrect in copied directives
&recursive_change_directives($server, $oldd->{'dom'},
			     $d->{'dom'}, 0, 0, 1, [ "server_name" ]);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();

# Re-setup the PHP mode
my $mode = &feature_get_web_php_mode($oldd);
delete($d->{'nginx_php_port'});
&feature_save_web_php_mode($d, $mode);

&virtual_server::register_post_action(\&print_apply_nginx);

&$virtual_server::second_print($virtual_server::text{'setup_done'});
return 1;
}

# feature_set_web_public_html_dir(&domain, subdir)
# Change the root path in the domain's server object
sub feature_set_web_public_html_dir
{
my ($d, $subdir) = @_;
my $server = &find_lock_domain_server($d);
$server || return &text('redirect_efind', $d->{'dom'});
my $oldroot = &nginx::find_value("root", $server);
my $root = $d->{'home'}."/".$subdir;
&nginx::save_directive($server, "root", [ $root ]);
my @fp = &nginx::find("fastcgi_param", $server);
foreach my $fp (@fp) {
	$fp->{'words'}->[1] =~ s/\Q$oldroot\E/$root/g;
	}
&nginx::save_directive($server, "fastcgi_param", \@fp);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_find_web_html_cgi_dirs(&domain)
# Use the root path in the domain's server to set public_html_dir and
# public_html_path
sub feature_find_web_html_cgi_dirs
{
my ($d) = @_;
my $server = &find_domain_server($d);
return undef if (!$server);
my $root = &nginx::find_value("root", $server);
return undef if (!$root);
$d->{'public_html_path'} = $root;
if ($root =~ /^\Q$d->{'home'}\E\/(.*)$/) {
	# Under home directory
	$d->{'public_html_dir'} = $1;
	}
elsif ($root eq $d->{'home'}) {
	# Same as home directory!
	$d->{'public_html_dir'} = ".";
	}
else {
	# Some other location not relative to the home
	delete($d->{'public_html_dir'});
	}
}

# feature_change_web_access_log(&domain, logfile)
# Update the access log location
sub feature_change_web_access_log
{
my ($d, $logfile) = @_;
return &change_nginx_log_file($d, $logfile, "access_log");
}

# feature_change_web_error_log(&domain, logfile)
# Update the error log location
sub feature_change_web_error_log
{
my ($d, $logfile) = @_;
return &change_nginx_log_file($d, $logfile, "error_log");
}

# feature_supports_sni([&domain])
# Returns 1 if Nginx supports SNI
sub feature_supports_sni
{
my $out = &backquote_command("$config{'nginx_cmd'} -V 2>&1 </dev/null");
return $out =~ /TLS\s+SNI\s+support\s+enabled/i ? 1 : 0;
}

sub template_section
{
return ("web", $text{'tmpl_section'});
}

# template_input(&template)
# Returns HTML for editing per-template options for this plugin
sub template_input
{
my ($tmpl) = @_;
my $dirs = $tmpl->{$module_name};
return &ui_table_row($text{'tmpl_directives'},
	&ui_radio($module_name."_mode",
		  $dirs eq "" ? 0 : $dirs eq "none" ? 1 : 2,
		  [ $tmpl->{'default'} ? ( ) : ( [ 0, $text{'tmpl_default'} ] ),
		    [ 1, $text{'tmpl_none'} ],
		    [ 2, $text{'tmpl_below'} ] ])."<br>\n".
	&ui_textarea($module_name."_dirs",
		     $dirs eq "none" ? "" : join("\n", split(/\t/, $dirs)),
		     10, 80));
}

# template_web_protocols_input(&template)
# Returns the HTTP/3 template option next to Virtualmin's HTTP/2 option
sub template_web_protocols_input
{
my ($tmpl) = @_;
my $rv;
if (&supports_http3()) {
	my $key = $module_name."_http3";
	my $enabled = $tmpl->{$key};
	$enabled = 0 if ($tmpl->{'default'} &&
			 (!defined($enabled) || $enabled eq ''));
	my @opts = ( [ 0, $virtual_server::text{'no'} ],
		     [ 1, $virtual_server::text{'yes'} ] );
	unshift(@opts, [ '', $text{'tmpl_default'} ]) if (!$tmpl->{'default'});
	$rv .= &ui_table_row($text{'tmpl_http3'},
		&ui_radio($key, $enabled, \@opts));
	}
return $rv;
}

# template_parse(&template, &in)
# Updates the given template object by parsing the inputs generated by
# template_input. All template fields must start with the module name.
sub template_parse
{
my ($tmpl, $in) = @_;
my $http3key = $module_name."_http3";
$tmpl->{$http3key} = $in->{$http3key} if (defined($in->{$http3key}));
my $mode = $in->{$module_name."_mode"};
if ($mode == 0) {
	$tmpl->{$module_name} = "";
	}
elsif ($mode == 1) {
	$tmpl->{$module_name} = "none";
	}
else {
	$tmpl->{$module_name} = join("\t", split(/\r?\n/, $in->{$module_name."_dirs"}));
	}
}

# change_nginx_log_file(&domain, file, name)
# Changes the log file for an access or error log
sub change_nginx_log_file
{
my ($d, $logfile, $name) = @_;

# Update Nginx config
my $server = &find_lock_domain_server($d);
$server || return &text('redirect_efind', $d->{'dom'});
my $obj = &nginx::find($name, $server);
my @w = $obj ? @{$obj->{'words'}} : ( );
my $old_logfile = shift(@w);
&nginx::save_directive($server, $name,
		[ { 'name' => $name,
		    'words' => [ $logfile, @w ] } ]);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);

# Actually move the file
if ($old_logfile && (!&same_file($logfile, $old_logfile) || -l $logfile)) {
        if (-e $logfile) {
                &unlink_file($logfile);
                }
        if (-r $old_logfile) {
                &rename_logged($old_logfile, $logfile);
                }
        }

# Fix logrotate config
if ($d->{'logrotate'}) {
        my $lconf = &virtual_server::get_logrotate_section($old_logfile);
        if ($lconf) {
                my $parent = &logrotate::get_config_parent();
                foreach my $n (@{$lconf->{'name'}}) {
                        if ($n eq $old_logfile) {
                                $n = $logfile;
                                }
                        }
                &logrotate::save_directive($parent, $lconf, $lconf);
                &flush_file_lines($lconf->{'file'});
                }
        }

return undef;
}

# set_nginx_log_permissions(&domain, file)
# Set log permissions, including rotated copies outside the domain home
sub set_nginx_log_permissions
{
my ($d, $log) = @_;
my $web_user = &get_nginx_user();
if (&virtual_server::is_under_directory($d->{'home'}, $log)) {
	# Keep permission changes inside the home limited to the domain user
	&virtual_server::set_permissions_as_domain_user($d, 0660, $log);
	}
else {
	# Nginx changes the owner on reopen, so retain access via the domain group
	my $gid = $d->{'gid'} || $d->{'ugid'};
	my @logs = &unique($log, &virtual_server::all_log_files($log));
	&set_ownership_permissions($web_user, $gid, 0660, @logs);
	}
}

# domain_server_names(&domain)
# Returns the list of server_name words for a domain
sub domain_server_names
{
my ($d) = @_;
return split(/\s+/, $d->{'dom_defnames'}) if ($d->{'dom_defnames'});
return ( $d->{'dom'}, "www.".$d->{'dom'}, "mail.".$d->{'dom'} );
}

# get_nginx_log(&domain, [errorlog])
# Returns the location of a log file for a domain's virtual host, or undef.
sub get_nginx_log
{
my ($d, $want_error) = @_;
my $s = &find_domain_server($d);
if ($s) {
	return &nginx::find_value($want_error ? "error_log" : "access_log", $s);
	}
return undef;
}

# get_nginx_user()
# Returns the use nginx runs as
sub get_nginx_user
{
my $conf = &nginx::get_config();
my $user = &nginx::find_value("user", $conf);
$user ||= &nginx::get_default("user");
return $user;
}

# setup_nginx_proxy_pass(&domain)
# Add proxying or frame forward directives for a domain, if enabled
sub setup_nginx_proxy_pass
{
my ($d) = @_;
if (!$d->{'proxy_pass_mode'}) {
	return undef;
	}
elsif ($d->{'proxy_pass_mode'} == 1) {
	# Add proxy
	return &feature_create_web_balancer($d,
		{ 'path' => '/', 'urls' => [ $d->{'proxy_pass'} ] });
	}
elsif ($d->{'proxy_pass_mode'} == 2) {
	# Add frame forward
	my $server = &find_lock_domain_server($d);
	$server || return &text('redirect_efind', $d->{'dom'});
	&virtual_server::create_framefwd_file($d);
	my $ff = &virtual_server::framefwd_file($d);
	my $phd = &virtual_server::public_html_dir($d);
	$ff =~ s/^\Q$phd\E//;
	&nginx::save_directive($server, [ ],
		[ { 'name' => 'rewrite',
		    'words' => [ '^/.*$', $ff, 'break' ] } ]);
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&virtual_server::register_post_action(\&print_apply_nginx);
	}
else {
	return "Unknown proxy mode $d->{'proxy_pass_mode'}";
	}
}

# remove_nginx_proxy_pass(&domain)
# Remove enabled proxying or frame forward directives for a domain
sub remove_nginx_proxy_pass
{
my ($d) = @_;
if (!$d->{'proxy_pass_mode'}) {
	return undef;
	}
elsif ($d->{'proxy_pass_mode'} == 1) {
	# Remove proxy for /
	my @bals = &feature_list_web_balancers($d);
	my ($balancer) = grep { $_->{'path'} eq '/' } @bals;
	return &feature_delete_web_balancer($d, $balancer) if ($balancer);
	return undef;
	}
elsif ($d->{'proxy_pass_mode'} == 2) {
	# Remove frame forward
	my $server = &find_lock_domain_server($d);
	$server || return &text('redirect_efind', $d->{'dom'});
	my $ff = &virtual_server::framefwd_file($d);
	my $phd = &virtual_server::public_html_dir($d);
	$ff =~ s/^\Q$phd\E//;
	my ($rewrite) = grep { $_->{'words'}->[0] eq '^/.*$' &&
			       $_->{'words'}->[1] eq $ff }
			     &nginx::find("rewrite", $server);
	if ($rewrite) {
		&nginx::save_directive($server, [ $rewrite ], [ ]);
		}
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&virtual_server::register_post_action(\&print_apply_nginx);
	return undef;
	}
else {
	return "Unknown proxy mode $d->{'proxy_pass_mode'}";
	}
}

sub fix_server_name_line
{
my ($l, $adoms) = @_;
if ($l =~ /^(\s*)server_name(\s+.*);/) {
	# Exclude server_name entries for alias domains
	my $indent = $1;
	my @sa = &nginx::split_words($2);
	@sa = grep { !($adoms->{$_} ||
		       /^([^\.]+)\.(\S+)/ && $adoms->{$2}) } @sa;
	return undef if (!@sa);
	$l = $indent."server_name ".&nginx::join_words(@sa).";";
	}
return $l;
}

# feature_get_domain_web_config(domain-name, port)
sub feature_get_domain_web_config
{
my ($dname, $port) = @_;
my $conf = &nginx::get_config();
my $http = &nginx::find("http", $conf);
return undef if (!$http);
my @servers = &nginx::find("server", $http);
foreach my $s (@servers) {
	my $obj = &nginx::find("server_name", $s);
	foreach my $name (@{$obj->{'words'}}) {
		if (lc($name) eq lc($dname)) {
			return $s;
			}
		}
	}
return undef;
}

# feature_get_domain_php_fpm_port(&domain)
sub feature_get_domain_php_fpm_port
{
my ($d) = @_;

# Get the port used in the Nginx config
my $server = &find_domain_server($d);
return (0, "No Nginx server found") if (!$server);
my @locs = &nginx::find("location", $server);
my ($loc) = grep { $_->{'words'}->[0] eq '~' &&
                   ($_->{'words'}->[1] eq '\.php$' ||
                        $_->{'words'}->[1] eq '\.php(/|$)') } @locs;
return (0, "No location block for .php files found") if (!$loc);
my ($pass) = &nginx::find("fastcgi_pass", $loc);
return (0, "No fastcgi_pass directive found") if (!$pass);
my $webport;
if ($pass->{'words'}->[0] =~ /^localhost:(\d+)/ ||
    $pass->{'words'}->[0] =~ /^127\.0\.0\.1:(\d+)/ ||
    $pass->{'words'}->[0] =~ /^unix:(\/\S+)/) {
	$webport = $1;
	}
else {
	return (0, "Unexpected fastcgi_pass directive : $pass->{'words'}->[0]");
	}

# Get the Nginx listen directive
my $fpmport;
$d->{'php_fpm_version'} = &resolve_php_fpm_version($d);
my $listen = &virtual_server::get_php_fpm_config_value($d, "listen");
if ($listen =~ /^\S+:(\d+)$/ ||
    $listen =~ /^(\d+)$/ ||
    $listen =~ /^(\/\S+)$/) {
        $fpmport = $1;
        }
return (0, "No listen directive found in FPM config") if (!$fpmport);

if ($fpmport ne $webport) {
        return (0, "Apache config port $webport does not ".
                   "match FPM config $fpmport");
        }
return ($fpmport =~ /^\d+$/ ? 1 : 2, $fpmport);
}

# feature_save_domain_php_fpm_port(&domain, socket)
sub feature_save_domain_php_fpm_port
{
my ($d, $socket) = @_;

# First update the Nginx config
my $server = &find_lock_domain_server($d);
return "No Nginx server found" if (!$server);
my @locs = &nginx::find("location", $server);
my ($loc) = grep { $_->{'words'}->[0] eq '~' &&
                   ($_->{'words'}->[1] eq '\.php$' ||
                        $_->{'words'}->[1] eq '\.php(/|$)') } @locs;
if (!$loc) {
	&nginx::unlock_all_config_files();
	return "No location block for .php files found";
	}
&nginx::save_directive($loc, "fastcgi_pass",
		[ $socket =~ /^\// ? "unix:$socket" : "127.0.0.1:$socket" ]);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);

# Second update the FPM server port
$d->{'php_fpm_version'} = &resolve_php_fpm_version($d, undef, 1);
my $conf = &virtual_server::get_php_fpm_config($d);
&virtual_server::save_php_fpm_config_value($d, "listen", $socket);
&virtual_server::register_post_action(
	\&virtual_server::restart_php_fpm_server, $conf);

return undef;
}

# feature_save_web_autoconfig(&domain, enabled)
# Enable or disable redirects for mail client auto-configuration
sub feature_save_web_autoconfig
{
my ($d, $enable) = @_;
my @autoconfig = &virtual_server::get_autoconfig_hostname($d);
my $server = &find_lock_domain_server($d);
return "No Nginx server found" if (!$server);

# Add or remove autoconfig alias names
my $sn = &nginx::find("server_name", $server);
my @oldsn = @{$sn->{'words'}};
my @newsn;
if ($enable) {
	# Add all autoconfig domains
	@newsn = &unique(@{$sn->{'words'}}, @autoconfig);
	}
else {
	# Remove all autoconfig domains
	@newsn = grep { &indexof($_, @autoconfig) < 0 } @oldsn;
	}
if (join(" ", @oldsn) ne join(" ", @newsn)) {
	$sn->{'words'} = \@newsn;
	&nginx::save_directive($server, "server_name", [ $sn ]);
	&nginx::flush_config_file_lines();
	&virtual_server::register_post_action(\&print_apply_nginx);
	}
&nginx::unlock_all_config_files();

# Add redirects to the CGI script
my @paths = ( "/mail/config-v1.1.xml",
	      "/.well-known/autoconfig/mail/config-v1.1.xml",
	      "/AutoDiscover/AutoDiscover.xml",
	      "/Autodiscover/Autodiscover.xml",
	      "/autodiscover/autodiscover.xml" );
my @redirs = &feature_list_web_redirects($d);
if ($enable) {
	# Add redirects for all paths
	foreach my $p (@paths) {
		my ($r) = grep { $_->{'path'} eq $p } @redirs;
		if (!$r) {
			$r = { 'path' => $p,
			       'http' => 1,
			       'https' => 1,
			       'code' => 307,
			       'dest' => "\$scheme://\$host/cgi-bin/autoconfig.cgi" };
			my $err = &feature_create_web_redirect($d, $r);
			return $err if ($err);
			}
		}
	}
else {
	# Remove redirects for all paths
	foreach my $p (@paths) {
		my ($r) = grep { $_->{'path'} eq $p } @redirs;
		if ($r) {
			my $err = &feature_delete_web_redirect($d, $r);
			return $err if ($err);
			}
		}
	}

return undef;
}

# feature_reset(&domain)
# Reset the Nginx config, but preserve redirects, protocols and PHP settings
sub feature_reset
{
my ($d) = @_;
my $ssl = $d->{'virtualmin-nginx-ssl'};
my $protocols = $ssl ? &feature_get_http_protocols($d) : undef;

# Save redirects, HTTP protocols, PHP version, PHP mode and per-directory settings
my (@redirs, $mode, @dirs);
if (!$d->{'alias'}) {
	@redirs = &virtual_server::list_redirects($d);
	$mode = &virtual_server::get_domain_php_mode($d);
	@dirs = &virtual_server::list_domain_php_directories($d);
	}

# Remove the SSL and regular websites
if ($ssl) {
	$d->{'virtualmin-nginx-ssl'} = 0;
	&virtualmin_nginx_ssl::feature_delete($d);
	}
$d->{'virtualmin-nginx'} = 0;
$d->{'web_nodeletelogs'} = 1;
&feature_delete($d);

# Recreate the SSL and regular websites
$d->{'virtualmin-nginx'} = 1;
$d->{'web_nodeletelogs'} = 0;
&feature_setup($d);
if ($ssl) {
	$d->{'virtualmin-nginx-ssl'} = 1;
	&virtualmin_nginx_ssl::feature_setup($d);
	&feature_save_http_protocols($d, $protocols) if (ref($protocols));
	}

if (!$d->{'alias'}) {
	# Put back redirects
	&$virtual_server::first_print(
		$virtual_server::text{'reset_webrestore'});
	foreach my $r (@redirs) {
		&virtual_server::create_redirect($d, $r);
		}

	# Put back PHP mode
	&virtual_server::save_domain_php_mode($d, $mode);

	# Put back per-domain PHP versions
	if ($mode ne "none" && $mode ne "mod_php") {
		foreach my $dir (@dirs) {
			&virtual_server::save_domain_php_directory(
				$d, $dir->{'dir'}, $dir->{'version'});
			}
		}
	&$virtual_server::first_print($virtual_server::text{'setup_done'});
	}

}

# supports_http3()
# Returns 1 if Nginx was built with the HTTP/3 module
sub supports_http3
{
my $out = &backquote_command("$config{'nginx_cmd'} -V 2>&1 </dev/null");
return $out =~ /(?:^|\s)--with-http_v3_module(?:\s|$)/ ? 1 : 0;
}

# is_quic_listen(&listen)
# Returns 1 if a listen directive accepts QUIC connections
sub is_quic_listen
{
my ($listen) = @_;
return scalar(grep { lc($_) eq 'quic' } @{$listen->{'words'}}) ? 1 : 0;
}

# server_http3_enabled(&server)
# Returns 1 if a server block has an active QUIC listener
sub server_http3_enabled
{
my ($server) = @_;
my $http3 = &nginx::find_value("http3", $server);
return 0 if (defined($http3) && lc($http3) eq 'off');
return scalar(grep { &is_quic_listen($_) }
		     &nginx::find("listen", $server)) ? 1 : 0;
}

# is_http3_alt_svc(&directive)
# Returns 1 for an Alt-Svc header that advertises HTTP/3
sub is_http3_alt_svc
{
my ($dir) = @_;
my @words = @{$dir->{'words'}};
return @words > 1 && lc($words[0]) eq 'alt-svc' &&
	$words[1] =~ /(?:^|,)\s*h3(?:-\d+)?\s*=/i ? 1 : 0;
}

# normalize_http3_reuseport()
# Keep reuseport on exactly one QUIC listener for each address and port
sub normalize_http3_reuseport
{
my $conf = &nginx::get_config();
my $http = &nginx::find("http", $conf);
return 0 if (!$http);

my %groups;
foreach my $server (&nginx::find("server", $http)) {
	foreach my $listen (&nginx::find("listen", $server)) {
		next if (!&is_quic_listen($listen));
		my ($ip, $port) = &nginx::split_ip_port(
			$listen->{'words'}->[0]);
		$ip = '*' if (!defined($ip) || $ip eq '0.0.0.0');
		push(@{$groups{lc($ip).":".$port}}, [ $server, $listen ]);
		}
	}

my %changed;
foreach my $group (values %groups) {
	my ($owner) = grep {
		my @words = @{$_->[1]->{'words'}};
		scalar(grep { $_ eq 'default' || $_ eq 'default_server' }
			     @words);
		} @$group;
	$owner ||= $group->[0];
	foreach my $entry (@$group) {
		my ($server, $listen) = @$entry;
		my @words = @{$listen->{'words'}};
		my $has = scalar(grep { lc($_) eq 'reuseport' } @words);
		if ($entry eq $owner && !$has) {
			push(@words, 'reuseport');
			}
		elsif ($entry ne $owner && $has) {
			@words = grep { lc($_) ne 'reuseport' } @words;
			}
		else {
			next;
			}
		$listen->{'words'} = \@words;
		$changed{"$server"} = $server;
		}
	}
foreach my $server (values %changed) {
	my @listen = &nginx::find("listen", $server);
	&nginx::save_directive($server, "listen", \@listen);
	}
return scalar(keys %changed);
}

# update_server_http3(&domain, &server, enabled)
# Adds or removes the HTTP/3 listeners and advertisement for a server block
sub update_server_http3
{
my ($d, $server, $enabled) = @_;
my @listen = &nginx::find("listen", $server);
my $changed = 0;

if ($enabled) {
	my %quic = map { $_->{'words'}->[0], 1 }
		   grep { &is_quic_listen($_) } @listen;
	foreach my $listen (@listen) {
		my @words = @{$listen->{'words'}};
		next if (&is_quic_listen($listen) ||
			 !scalar(grep { lc($_) eq 'ssl' } @words) ||
			 $quic{$words[0]});
		my @qwords = ( $words[0], 'quic' );
		push(@qwords, grep { $_ eq 'default' || $_ eq 'default_server' }
				     @words);
		push(@listen, { 'name' => 'listen', 'words' => \@qwords });
		$quic{$words[0]} = 1;
		$changed++;
		}
	}
else {
	my @keep = grep { !&is_quic_listen($_) } @listen;
	$changed += @listen - @keep;
	@listen = @keep;
	}
&nginx::save_directive($server, "listen", \@listen) if ($changed);

# Keep protocol negotiation explicit when the feature is enabled
my @http3 = &nginx::find("http3", $server);
if ($enabled && (@http3 != 1 ||
			 lc($http3[0]->{'words'}->[0] || '') ne 'on')) {
	&nginx::save_directive($server, "http3", [ "on" ]);
	$changed++;
	}
elsif (!$enabled && @http3) {
	&nginx::save_directive($server, "http3", [ ]);
	$changed++;
	}

# Replace any HTTP/3 advertisement with the canonical SSL port
my @headers = &nginx::find("add_header", $server);
my @h3headers = grep { &is_http3_alt_svc($_) } @headers;
my $alt = 'h3=":'.($d->{'web_sslport'} || 443).'"; ma=86400';
my $header_ok = @h3headers == 1 &&
	$h3headers[0]->{'words'}->[1] eq $alt &&
	scalar(grep { lc($_) eq 'always' }
		@{$h3headers[0]->{'words'}});
if (@h3headers && (!$enabled || !$header_ok)) {
	&nginx::save_directive($server, \@h3headers, [ ]);
	$changed++;
	}
if ($enabled && !$header_ok) {
	my $header = { 'name' => 'add_header',
		       'words' => [ 'Alt-Svc', $alt, 'always' ] };
	&nginx::save_directive($server, [ ], [ $header ]);
	$changed++;
	}

$changed += &normalize_http3_reuseport();
return $changed;
}

# template_http3_enabled(&template)
# Returns the effective HTTP/3 setting for an Nginx server template
sub template_http3_enabled
{
my ($tmpl) = @_;
my $key = $module_name."_http3";
my $enabled = $tmpl->{$key};
if (!$tmpl->{'default'} && (!defined($enabled) || $enabled eq '')) {
	my $def = &virtual_server::get_template(0);
	$enabled = $def->{$key} if ($def);
	}
return $enabled ? 1 : 0;
}

# feature_get_supported_http_protocols(&domain)
# Returns the protocols supported by Nginx for an SSL website
sub feature_get_supported_http_protocols
{
my ($d) = @_;
if ($d->{'virtualmin-nginx-ssl'}) {
	return [ 'http/1.1', 'h2', &supports_http3() ? ( 'h3' ) : ( ) ];
	}
return [];
}

# feature_get_http_protocols(&domain)
# Returns the protocols enabled for an SSL website
sub feature_get_http_protocols
{
my ($d) = @_;
if ($d->{'virtualmin-nginx-ssl'}) {
	my $s = &find_domain_server($d);
	return "No Nginx server found!" if (!$s);
	my @protocols = ('http/1.1');
	my $has_http2 = 0;
	foreach my $l (&nginx::find("listen", $s)) {
		my @w = @{$l->{'words'}};
		if (&indexof("ssl", @w) >= 0 && &indexof("http2", @w) >= 0) {
			$has_http2 = 1;
			}
		}
	my $http2 = &nginx::find_value("http2", $s);
	if ($http2 && lc($http2) eq 'on') {
		$has_http2 = 1;
		}
	push(@protocols, 'h2') if ($has_http2);
	push(@protocols, 'h3') if (&server_http3_enabled($s));
	return \@protocols;
	}
return [];
}

# feature_save_http_protocols(&domain, &protocols)
# Turns HTTP/2 and HTTP/3 on or off for an SSL website
sub feature_save_http_protocols
{
my ($d, $prots) = @_;
if ($d->{'virtualmin-nginx-ssl'}) {
	my $http3 = &indexof('h3', @$prots) >= 0;
	return &text('feat_ehttp3') if ($http3 && !&supports_http3());
	my $s = &find_lock_domain_server($d);
	return "No Nginx server found!" if (!$s);
	my $restart = &server_http3_enabled($s) != $http3;
	my @listen = &nginx::find("listen", $s);
	my @http2 = &nginx::find("http2", $s);
	foreach my $l (@listen) {
		my @w = @{$l->{'words'}};
		if (&indexof("ssl", @w) >= 0) {
			# Found one to modify
			if (!@http2 && &indexof("h2", @$prots) >= 0) {
				@w = &unique(@w, "http2");
				}
			else {
				@w = grep { $_ ne "http2" } @w;
				}
			$l->{'words'} = \@w;
			}
		}
	&nginx::save_directive($s, "listen", \@listen);
	if (@http2) {
		&nginx::save_directive($s, "http2",
			&indexof("h2", @$prots) >= 0 ? [ "on" ] : [ ]);
		}
	&update_server_http3($d, $s, $http3);
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	# Fully restart when changing QUIC sockets so old reuseport workers
	# cannot receive handshakes using the previous server configuration
	&virtual_server::register_post_action(\&print_apply_nginx, $restart);
	}
return undef;
}

# feature_get_web_server_names(&domain)
# Returns a list of HTTP hostnames that Nginx accepts for this domain
sub feature_get_web_server_names
{
my ($d) = @_;
my $s = &find_domain_server($d);
return "No Nginx server found!" if (!$s);
my $obj = &nginx::find("server_name", $s);
return $obj ? $obj->{'words'} : [ ];
}

# feature_save_web_server_names(&domain, &hostnames)
# Updates the list of HTTP hostnames that Nginx accepts for this domain
sub feature_save_web_server_names
{
my ($d, $sn) = @_;
my $s = &find_lock_domain_server($d);
return "No Nginx server found!" if (!$s);
my $obj = &nginx::find("server_name", $s);
$obj ||= { 'name' => 'server_name' };
$obj->{'words'} = $sn;
&nginx::save_directive($s, "server_name", [ $obj ]);
&nginx::flush_config_file_lines();
&nginx::unlock_all_config_files();
&virtual_server::register_post_action(\&print_apply_nginx);
return undef;
}

# feature_web_get_domain_cgi_mode(&domain)
# Returns 'fcgiwrap' if enabled for a domain, undef otherwise
sub feature_web_get_domain_cgi_mode
{
my ($d) = @_;
return $d->{'nginx_fcgiwrap_port'} ? 'fcgiwrap' : undef;
}

# feature_web_save_domain_cgi_mode(&domain, mode)
# Enable or disable CGIs with fcgiwrap
sub feature_web_save_domain_cgi_mode
{
my ($d, $mode) = @_;
if ($mode eq 'fcgiwrap' && !$d->{'nginx_fcgiwrap_port'}) {
	my ($ok, $port) = &setup_fcgiwrap_server($d);
	if ($ok) {
		$d->{'nginx_fcgiwrap_port'} = $port;
		}
	else {
		return $port;
		}
	&virtual_server::lock_domain($d);
	&virtual_server::save_domain($d);
	&virtual_server::unlock_domain($d);

	# Service setup may have allowed another domain to move this server.
	my $server = &find_lock_domain_server($d);
	return &text('feat_efind', $d->{'dom'}) if (!$server);
	my $cloc = { 'name' => 'location',
		     'words' => [ '/cgi-bin/' ],
		     'type' => 1,
		     'members' => [
		       { 'name' => 'gzip',
			 'words' => [ 'off' ] },
		       { 'name' => 'root',
			 'words' => [ $d->{'home'}.'/cgi-bin' ] },
		       { 'name' => 'fastcgi_pass',
			 'words' => [ 'unix:'.$port ] },
		       { 'name' => 'fastcgi_param',
			 'words' => [ 'SCRIPT_FILENAME',
				      $d->{'home'}.'$fastcgi_script_name' ] },
		     ]
		   };
	foreach my $p (&list_fastcgi_params($server)) {
		next if ($p->[0] eq 'SCRIPT_FILENAME');
		push(@{$cloc->{'members'}},
		     { 'name' => 'fastcgi_param',
		       'words' => [ @$p ] });
		}
	&nginx::save_directive($server, [ ], [ $cloc ]);
	&nginx::flush_config_file_lines();
	&nginx::unlock_all_config_files();
	&virtual_server::register_post_action(\&print_apply_nginx);
	}
elsif ($mode eq '' && $d->{'nginx_fcgiwrap_port'}) {
	&delete_fcgiwrap_server($d);
	delete($d->{'nginx_fcgiwrap_port'});
	&virtual_server::lock_domain($d);
	&virtual_server::save_domain($d);
	&virtual_server::unlock_domain($d);
	# Find the current CGI block under the lock before removing it.
	my $server = &find_lock_domain_server($d);
	return &text('feat_efind', $d->{'dom'}) if (!$server);
	my ($cgi) = grep { $_->{'words'}->[0] eq '/cgi-bin/' }
			 &nginx::find("location", $server);
	if ($cgi) {
		&nginx::save_directive($server, [ $cgi ], [ ]);
		&nginx::flush_config_file_lines();
		&virtual_server::register_post_action(\&print_apply_nginx);
		}
	&nginx::unlock_all_config_files();
	}
return undef;
}

# replace_apache_vars(string, [to-nginx])
# Swap Apache and Nginx request vars
sub replace_apache_vars
{
my ($dest, $nginx) = @_;
my %vmap = ( '%{HTTP_HOST}', '$host',
	     '%{HTTP_PORT}', '$port',
	   );
if (!$nginx) {
	%vmap = reverse(%vmap);
	}
foreach my $k (keys %vmap) {
	$dest =~ s/\Q$k\E/$vmap{$k}/g;
	}
return $dest;
}

# feature_add_protected_dir(&domain, &opts)
# Add a protected directory to a domain
# unless already exists. If exists with a 
# different auth user file return an error.
# Returns 0 on success (added), -1 if exists
# correctly, 1 if exists with a different
# auth user file, -2 if no server found
sub feature_add_protected_dir
{
my ($d, $opts) = @_;
my ($err, $status);
&nginx::lock_all_config_files();
my $server = &find_domain_server($d);
if (!$server) {
	$err = $text{'server_eexist'};
	&nginx::unlock_all_config_files();
	return wantarray ? ($err, -2) : $err;
	}
my $public_html_dir = &virtual_server::public_html_dir($d);
$opts->{'protected_dir'} =~ s/^\Q$public_html_dir\E|^\Q$d->{'home'}\E//g;
$opts->{'protected_dir'} ||= '/';
my @locs = &nginx::find("location", $server);
my ($loc) = grep {
	if ($opts->{'protected_dir'} eq '/') {
		$_->{'words'}->[0] eq $opts->{'protected_dir'}
		}
	else {
		$_->{'words'}->[0] =~ /\Q$opts->{'protected_dir'}\E$/ 
		}	
} @locs;
if ($loc) {
	my ($contains_auth_basic_user_file) =
			grep { $_->{name} eq 'auth_basic_user_file' } @{$loc->{members}};
	if ($contains_auth_basic_user_file &&
	    $contains_auth_basic_user_file->{'value'} &&
	    $contains_auth_basic_user_file->{'value'} ne $opts->{'protected_user_file_path'}) {
			$err = &text('feat_addprotected',
				$opts->{'protected_dir'}, $contains_auth_basic_user_file->{'value'});
			$status = 1;
		}
	else {
		$status = -1;
		}
	}
else {
	my $protected = {
		'name' => 'location',
		'words' => [ $opts->{'protected_dir'} ],
		'type' => 1,
		'members' => [
			{ 'name' => 'auth_basic',
			  'words' => [ $opts->{'protected_name'} ] },
			{ 'name' => 'auth_basic_user_file',
			  'words' => [ $opts->{'protected_user_file_path'} ] },
			{ 'name' => 'location',
			  'words' => [ '~', "\/\\".$opts->{'protected_user_file'}."\$" ],
			  'type' => 1,
			  'members' => [
			    { 'name' => 'deny',
			      'words' => [ 'all' ] },
			  ]
			}
		]
	};
	&nginx::save_directive($server, [ ], [ $protected ]);
	&nginx::flush_config_file_lines();
	&virtual_server::push_all_print();
	&virtual_server::set_all_null_print();
	&virtual_server::register_post_action(\&print_apply_nginx);
	&virtual_server::run_post_actions();
	&virtual_server::pop_all_print();
	$status = 0;
	}
&nginx::unlock_all_config_files();
return wantarray ? ($err, $status) : $err;
}

# feature_delete_protected_dir(&domain, &opts)
# Delete a protected directory from a domain's
# Nginx config. Returns 0 on success, 1 if
# the protected directory exists with a different
# auth user file, -2 if no server found
sub feature_delete_protected_dir
{
my ($d, $opts) = @_;
my ($err, $status);
&nginx::lock_all_config_files();
my $server = &find_domain_server($d);
if (!$server) {
	$err = $text{'server_eexist'};
	&nginx::unlock_all_config_files();
	return wantarray ? ($err, -2) : $err;
	}
my $public_html_dir = &virtual_server::public_html_dir($d);
my $protected_dir = $opts->{'protected_dir'};
$protected_dir = '/' if ($protected_dir eq $public_html_dir);
my @locs = &nginx::find("location", $server);
my ($loc) = grep { $protected_dir =~ /\Q$_->{'words'}->[0]\E$/ } @locs;
if ($loc) {
	my ($contains_auth_basic_user_file) =
			grep { $_->{name} eq 'auth_basic_user_file' } @{$loc->{members}};
	if ($contains_auth_basic_user_file &&
	    $contains_auth_basic_user_file->{'value'}) {
		if ($contains_auth_basic_user_file->{'value'} eq $opts->{'protected_user_file_path'}) {
			# Can delete the location block
			&nginx::save_directive($server, [ $loc ], [ ]);
			&nginx::flush_config_file_lines();
			&virtual_server::push_all_print();
			&virtual_server::set_all_null_print();
			&virtual_server::register_post_action(\&print_apply_nginx);
			&virtual_server::run_post_actions();
			&virtual_server::pop_all_print();
			$status = 0;
			}
		else {
			my $protected_dir = $opts->{'protected_dir'};
			$protected_dir =~ s/\/.*?([^\/]+$)/$1/;
			my $auth_basic_user_file = $contains_auth_basic_user_file->{'value'};
			$auth_basic_user_file =~ s/^\Q$public_html_dir\E|^\Q$d->{'home'}\E//g;
			$auth_basic_user_file =~ s/^\///;
			$err = &text('feat_delprotected', $protected_dir, $auth_basic_user_file);
			$status = 1;
			}
		}
	}
&nginx::unlock_all_config_files();
return wantarray ? ($err, $status) : $err;
}

# feature_sysinfo()
# Returns Nginx and available PHP version
sub feature_sysinfo
{
my @rv = ( [ $text{'sysinfo_nginx'}, &nginx::get_nginx_version() ] );
my @avail = &virtual_server::list_available_php_versions();
my @vers;
foreach my $a (grep { $_->[1] } @avail) {
	my $out = &virtual_server::get_php_version($a->[1]);
	if ($out) {
		push(@vers, $out);
		}
	else {
		push(@vers, $a->[0]);
		}
	}
if (@vers) {
	push(@rv, [ $virtual_server::text{'sysinfo_php'},
			join(", ", @vers) ]);
	}
return @rv;
}

# feature_reset_also(&domain)
# Chain reset SSL if enabled on full reset
sub feature_reset_also
{
my ($d) = @_;
return $d->{'virtualmin-nginx-ssl'} ? ('virtualmin-nginx-ssl') : ( );
}

# update_listen_ips(&domain, &server, old-ip-string, new-ip-string)
# If an IPv4 or v6 address has changed, been added or removed, update IP
# addresses in the listen block
sub update_listen_ips
{
my ($d, $server, $old_ip, $new_ip) = @_;
return 0 if ($old_ip eq $new_ip);
my $rv = 0;
my @listen = &nginx::find("listen", $server);
my @newlisten;
foreach my $l (@listen) {
	my @words = @{$l->{'words'}};
	if ($old_ip && $words[0] eq $old_ip) {
		# Found old address with no port - replace or remove
		if ($new_ip) {
			$words[0] = $new_ip;
			push(@newlisten, { 'words' => \@words });
			}
		$rv++;
		}
	elsif ($old_ip && $words[0] =~ /^\Q$old_ip\E:(\d+)$/) {
		# Found old address with a port - replace with the
		# same port or remove
		if ($new_ip) {
			$words[0] = $new_ip.":".$1;
			push(@newlisten, { 'words' => \@words });
			}
		$rv++;
		}
	else {
		# Preserve unrelated listen directives
		push(@newlisten, { 'words' => \@words });
		}
	}
if ($new_ip && !$old_ip && $config{'listen_mode'} ne '0') {
	# Need to add an IP address
	my $port = $d->{'web_port'} == 80 ? '' : ':'.$d->{'web_port'};
	my $sslport = ':'.$d->{'web_sslport'};
	push(@newlisten, { 'words' => [ $new_ip.$port ] });
	$rv++;
	if ($d->{'virtualmin-nginx-ssl'}) {
		# Also needs an SSL port
		push(@newlisten, { 'words' => [ $new_ip.$sslport, 'ssl' ] });
		$rv++;
		}
	}
&nginx::save_directive($server, "listen", \@newlisten);
return $rv;
}

1;
