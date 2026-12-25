module main

import cli
import os

const default_db_path = 'db.turnip'

fn main() {
	// The arguments that set a field (such as -set-love=true) are not flags of
	// a command, as the field is in the name.
	args, sets := take_set_args(take_verbose_arg(os.args)) or {
		eprintln('error: ${err.msg()}')
		exit(1)
	}
	if sets.len > 0 && (args.len < 2 || (kind_of(args[1]) == none && args[1] !in [
		'views',
		'settings',
	])) {
		eprintln('error: -set-${sets[0].field} is only for: turnip ${kinds.map(it.name).join(', ')}, views, settings')
		exit(1)
	}
	mut app := cli.Command{
		name:        'turnip'
		description: 'Organizes audio files, specializing in DJ mixes.'
		version:     '0.0.1'
		posix_mode:  true
		commands:    [
			cli.Command{
				name:        'init'
				usage:       '[path]'
				description: 'Create a new database (${default_db_path} if no path is given).'
				execute:     fn (cmd cli.Command) ! {
					if cmd.args.len > 1 {
						return error('init takes at most one path')
					}
					path := if cmd.args.len == 1 { cmd.args[0] } else { default_db_path }
					init_db(path)!
					println('created ${path}')
				}
			},
			cli.Command{
				name:        'sync'
				usage:       '[path...]'
				description: 'Scan files and directories for audio files and add them to the database. Without a path it is the root directory of the settings.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:        .bool
						name:        'force'
						description: 'Read every file again, even if it has not been modified.'
					},
					cli.Flag{
						flag:        .bool
						name:        'remove'
						description: 'Remove the mixes in the paths whose files do not exist any more, with their tracklists, listens and addresses.'
					},
					cli.Flag{
						flag:        .bool
						name:        'dry-run'
						description: 'Only show what would be added, updated, read and removed, without changing anything.'
					},
					cli.Flag{
						flag:        .bool
						name:        'organize'
						description: 'After the sync, move the files that were added or updated to where they go in the root directory, as turnip organize does.'
					},
				]
				execute:     fn (cmd cli.Command) ! {
					db_path := cmd.flags.get_string('db')!
					paths := sync_paths(db_path, cmd.args)!
					dry_run := cmd.flags.get_bool('dry-run')!
					check_given(cmd.args.join(' '))!
					move_files := cmd.flags.get_bool('organize')!
					// Nothing is synced if nothing can be moved.
					if move_files {
						new_organizer(db_path)!
					}
					stats := sync_with(db_path, paths, SyncOptions{
						force:   cmd.flags.get_bool('force')!
						remove:  cmd.flags.get_bool('remove')!
						dry_run: dry_run
					})!
					mut organized := ''
					if move_files && !dry_run && stats.changed.len > 0 {
						moved := organize_files(db_path, stats.changed, false)!
						organized = '${moved.moved} moved, ${moved.unchanged} already there, ${moved.skipped} not moved${if moved.failed > 0 {
							', ${moved.failed} failed'
						} else {
							''
						}}'
					}
					removed := if cmd.flags.get_bool('remove')! {
						', ${stats.removed} removed'
					} else {
						''
					}
					println('${stats.added} added, ${stats.updated} updated, ${stats.unchanged} unchanged${removed}, ${stats.failed} failed')
					println('${stats.cues} cue sheets with ${stats.tracks} tracks, ${stats.cues_unchanged} unchanged, ${stats.cues_skipped} skipped')
					if organized != '' {
						println(organized)
					}
					if dry_run {
						println('This was a dry run, so nothing was changed.')
					}
					if stats.failed > 0 {
						exit(1)
					}
				}
			},
			cli.Command{
				name:        'fields'
				usage:       '[type]'
				description: 'Show the fields of a type (${kinds.map(it.name).join(', ')}) that a query can use, or of all of them. They are from the fields table of the database.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					if cmd.args.len > 1 {
						return error('fields takes at most one type')
					}
					db_path := cmd.flags.get_string('db')!
					for i, kind in kinds {
						if cmd.args.len == 1 && cmd.args[0] != kind.name {
							continue
						}
						if cmd.args.len == 0 && i > 0 {
							println('')
						}
						print_fields(kind, find_fields(db_path, kind))
					}
					if cmd.args.len == 1 && kind_of(cmd.args[0]) == none {
						return error('"${cmd.args[0]}" is not a type, they are: ${kinds.map(it.name).join(', ')}')
					}
				}
			},
			cli.Command{
				name:          'view'
				usage:         '<id>'
				description:   'List what a view of the app has, by running its query. The views and their IDs are listed by: turnip views.'
				required_args: 1
				flags:         [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:       fn (cmd cli.Command) ! {
					if cmd.args.len > 1 {
						return error('view takes one ID')
					}
					kind, result := view_result(cmd.flags.get_string('db')!, cmd.args[0])!
					print_result(kind, result)
				}
			},
			cli.Command{
				name:        'views'
				usage:       '[id] [-set-FIELD=value...]'
				description: 'List the views of the app (its tabs), or change one. With an ID and -set-name=..., -set-query=... or -set-main=true the view is changed. With --add and a type (${view_kinds.join(', ')}) a view is added, which can have the same set. With an ID and --remove the view is removed. With an ID and --duplicate a copy of the view is added as the tab after it, which can have the same set (except main), and is named as the view with a number without a name. A query is as for the command of the type: SQL, or only what follows the FROM.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:        .string
						name:        'add'
						description: 'Add a view of this type.'
					},
					cli.Flag{
						flag:        .bool
						name:        'remove'
						description: 'Remove the view.'
					},
					cli.Flag{
						flag:        .bool
						name:        'duplicate'
						description: 'Add a copy of the view as the tab after it.'
					},
				]
				execute:     fn [sets] (cmd cli.Command) ! {
					db_path := cmd.flags.get_string('db')!
					add := cmd.flags.get_string('add')!
					remove := cmd.flags.get_bool('remove')!
					duplicate := cmd.flags.get_bool('duplicate')!
					if duplicate {
						if add != '' || remove {
							return error('--duplicate can not be with --add or --remove')
						}
						if cmd.args.len != 1 {
							return error('--duplicate takes the ID of the view to copy, they are listed by: turnip views')
						}
						view := duplicate_view(db_path, cmd.args[0], sets)!
						print_views([view])
						println('')
						println('1 view added')
						return
					}
					if add != '' {
						if cmd.args.len > 0 || remove {
							return error('--add takes only the type and what to set, as the view gets a new ID')
						}
						view := create_view(db_path, add, sets)!
						print_views([view])
						println('')
						println('1 view added')
						return
					}
					if cmd.args.len > 1 {
						return error('views takes at most one ID')
					}
					if cmd.args.len == 0 {
						if sets.len > 0 || remove {
							return error('which view? Its ID is needed, they are listed by: turnip views')
						}
						print_views(find_views(db_path)!)
						return
					}
					if remove {
						if sets.len > 0 {
							return error('a view that is removed can not be set')
						}
						view := find_view(db_path, cmd.args[0])!
						remove_view(db_path, view.id)!
						print_views([view])
						println('')
						println('1 view removed')
						return
					}
					if sets.len == 0 {
						print_views([find_view(db_path, cmd.args[0])!])
						return
					}
					print_views([update_view(db_path, cmd.args[0], sets)!])
					println('')
					println('1 view changed')
				}
			},
			cli.Command{
				name:        'settings'
				usage:       '[-set-NAME=value...]'
				description: 'List the settings, each as the argument that sets it to what it is, or set them with those arguments. For each field of a mix that the edit page sets, -set-1001tracklists-FIELD is what it is set to from its tracklist on 1001Tracklists, which can have the variables of a tracklist in it (${tracklist_variables.map('\${' + it.name + '}').join(', ')}) and expressions of SQL with them, and the fields of the mix as it is now (such as file_comment), as columns (such as \${{ UPPER(import_title) }}), and -set-1001tracklists-FIELD-enabled=true is if it is set at all.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:        .bool
						name:        'dry-run'
						description: 'Only show what setting -set-ignore-labels or -set-comment-labels would change of the labels and the comments of tracks that the database has, without changing anything.'
					},
				]
				execute:     fn [sets] (cmd cli.Command) ! {
					db_path := cmd.flags.get_string('db')!
					if cmd.args.len > 0 {
						return error('settings only takes -set-NAME=value, not: ${cmd.args.map(shell_quote(it)).join(' ')}')
					}
					if cmd.flags.get_bool('dry-run')! {
						lines := dry_run_settings(db_path, sets)!
						for line in lines {
							println(line)
						}
						if lines.len == 0 {
							println('nothing would change')
						}
						return
					}
					update_settings(db_path, sets)!
					print_settings(find_settings(db_path)!)
				}
			},
			cli.Command{
				name:        'import'
				usage:       '<mix> [page]'
				description: 'Keep the page of the tracklist of a mix (by its ID) on 1001Tracklists, and show the fields that the settings of 1001Tracklists set from it, as the arguments that set them (see: turnip mixes -help). The page is the whole HTML of the page as the browser has it (what the bookmark of the app sends), from a file, or - for what is read from the input. It is kept as mix_page_cache, in place of the one that the mix had. Without a page, the page that the mix has kept is read again, such as when turnip reads more from it. With --set the fields are set as well, as turnip mixes does.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:        .bool
						name:        'set'
						description: 'Set the fields of the mix as well, which writes its file.'
					},
					cli.Flag{
						flag:        .bool
						name:        'dry-run'
						description: 'With --refill, only show everything that the page of each mix would set (as turnip import shows it), without setting anything.'
					},
					cli.Flag{
						flag:        .bool
						name:        'refill'
						description: 'Instead of one mix, set the fields of every mix that has kept a page (and only the fields of the mix itself, such as mix_title, which are only in the database) from it, by the settings. No file is written.'
					},
				]
				execute:     fn (cmd cli.Command) ! {
					db_path := cmd.flags.get_string('db')!
					if cmd.flags.get_bool('refill')! {
						ids := run_query(db_path, 'SELECT id FROM mixes_data WHERE page_gzip IS NOT NULL ORDER BY id')!.rows.map(it[0].text)
						mut progress := &Progress{
							label: 'Refilling'
						}
						n := refill_mixes(db_path, ids, cmd.flags.get_bool('dry-run')!, fn [mut progress] (done int, total int) {
							progress.print(done, total)
						}) or {
							progress.end()
							return err
						}
						progress.end()
						println('${n} of ${ids.len} mixes with a kept page were set')
						return
					}
					if cmd.args.len < 1 || cmd.args.len > 2 {
						return error('turnip import needs the ID of a mix, and the file of the page of its tracklist (or - for the input) unless it is the one that it has kept')
					}
					id := cmd.args[0]
					if cmd.args.len == 2 {
						page := if cmd.args[1] == '-' {
							os.get_raw_lines_joined()
						} else {
							os.read_file(cmd.args[1])!
						}
						keep_tracklist_page(db_path, id, page)!
					}
					sets := tracklist_page_sets(db_path, id)!
					for set in sets {
						println(setting_arg(set.field, set.value))
					}
					if cmd.flags.get_bool('set')! && sets.len > 0 {
						set_mixes(db_path, [id], sets)!
					}
				}
			},
			cli.Command{
				name:        'likes'
				usage:       '[mix...]'
				description: 'Love the tracks that are liked (their heart is on) on the kept pages of the tracklists of mixes on 1001Tracklists (see: turnip import), of the mixes with the IDs, or else of every mix that has one. A page only has the likes when it was saved while signed in to the site. A track of the page is the track of the tracklist of the mix that is at its place with an artist and a title that are alike. A track that is not liked is not changed.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:        .bool
						name:        'dry-run'
						description: 'Only show what would be loved.'
					},
				]
				execute:     fn (cmd cli.Command) ! {
					love_liked_tracks(cmd.flags.get_string('db')!, cmd.args, cmd.flags.get_bool('dry-run')!)!
				}
			},
			cli.Command{
				name:        'organize'
				usage:       '[query]'
				description: 'Move the files of the mixes into the root directory (set by: turnip settings -set-root-dir=PATH), each to the path that -set-file-name makes from its fields, such as ${default_file_name}. Its cue sheet is moved with it, and the database is changed to where they are. The query is as for: turnip mixes, which is all of them without one. Every move is shown, numbered, after how many there are. With --dry-run nothing is moved.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:        .bool
						name:        'dry-run'
						description: 'Only show what would be moved.'
					},
				]
				execute:     fn (cmd cli.Command) ! {
					dry_run := cmd.flags.get_bool('dry-run')!
					check_given(cmd.args.join(' '))!
					stats := organize(cmd.flags.get_string('db')!, cmd.args.join(' '), dry_run)!
					println('')
					mut summary := if dry_run {
						'nothing moved (--dry-run)'
					} else {
						'${stats.moved} moved'
					}
					summary += ', ${stats.unchanged} already there, ${stats.skipped} skipped'
					if stats.failed > 0 {
						summary += ', ${stats.failed} failed'
					}
					println(summary)
					if stats.failed > 0 {
						exit(1)
					}
				}
			},
			cli.Command{
				name:        'search'
				usage:       '<words>'
				description: 'Find the first ${search_limit} mixes (the newest first) that have every word in their artist or title. A word can be any part of one, and case and accents do not matter.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					if cmd.args.len == 0 {
						return error('search needs the words to find, such as: turnip search tiesto 650')
					}
					print_matches(search_mixes(cmd.flags.get_string('db')!, cmd.args.join(' '),
						search_limit)!)
				}
			},
			cli.Command{
				name:        'stats'
				description: 'Show the totals of everything in the database.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					if cmd.args.len > 0 {
						return error('stats does not take any arguments')
					}
					print_stats(library_stats(cmd.flags.get_string('db')!)!)
				}
			},
			cli.Command{
				name:        'app'
				description: 'Start the web app.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
					cli.Flag{
						flag:          .string
						name:          'host'
						description:   'The address to listen on. Only this computer can reach the default.'
						default_value: ['127.0.0.1']
					},
					cli.Flag{
						flag:          .int
						name:          'port'
						description:   'The port to listen on.'
						default_value: ['8080']
					},
				]
				execute:     fn (cmd cli.Command) ! {
					if cmd.args.len > 0 {
						return error('app does not take any arguments')
					}
					run_app(cmd.flags.get_string('db')!, cmd.flags.get_string('host')!,
						cmd.flags.get_int('port')!)!
				}
			},
		]
	}
	// Each kind has a command that lists it, before "fields".
	for i, kind in kinds {
		app.commands.insert(2 + i, kind_command(kind, sets))
	}
	app.setup()
	// The help of the command of a kind also has its fields, which are from the
	// database if there is one.
	if args.len > 2 && args[2..].any(it in ['-help', '--help', '-h']) {
		if kind := kind_of(args[1]) {
			for command in app.commands {
				if command.name == kind.name {
					println(command.help_message())
				}
			}
			mut db_path := default_db_path
			for i, arg in args {
				if arg in ['--db', '-db'] && i + 1 < args.len {
					db_path = args[i + 1]
				} else if arg.starts_with('--db=') {
					db_path = arg.all_after('=')
				}
			}
			print_fields(kind, find_fields(db_path, kind))
			return
		}
	}
	app.parse(command_args(args))
}

// anywhere_flags are the flags that are true or false, which can be anywhere
// in a command, as -set- can. Otherwise one after the query would be taken as
// part of it.
const anywhere_flags = ['dry-run', 'organize', 'force', 'remove', 'clean-parents']

// value_flags are the flags that have a value (such as -port 8080 or
// -port=8080), which stay where they are.
const value_flags = ['db', 'host', 'port', 'add']

// command_args are the arguments of turnip as the commands take them: a flag
// of several letters can have one dash (as -set- does), and anywhere_flags are
// before the other arguments of the command.
fn command_args(args []string) []string {
	mut flags := []string{}
	mut rest := []string{}
	for i, arg in args {
		name := arg.trim_left('-')
		dashes := arg.len - name.len
		if i >= 2 && dashes in [1, 2] && name in anywhere_flags {
			flags << '--' + name
		} else if dashes == 1 && name.all_before('=') in value_flags {
			rest << '-' + arg
		} else if arg == '-help' {
			rest << '--help'
		} else {
			rest << arg
		}
	}
	if rest.len < 2 {
		return rest
	}

	mut all := rest[..2].clone()
	all << flags
	all << rest[2..]

	return all
}

// remove_descriptions are what -remove does to each kind (see remove_kind).
const remove_descriptions = {
	'mixes':     'Remove the mixes that the query lists from the database, with their tracklists, listens and addresses. Their files are not touched, so a sync adds a file that still exists again.'
	'tracks':    'Remove the tracks that the query lists, which can only be the ones that are in no tracklist.'
	'artists':   'Remove the artists that the query lists, which can only be the ones that no mix or track has.'
	'labels':    'Remove the labels that the query lists, which can only be the ones that no track has. With -force a label that tracks have is taken away from them first, in their cue sheets (and the titles of their tracks) too.'
	'groupings': 'Remove the groupings that the query lists, which can only be the ones that no mix has.'
	'genres':    'Remove the genres that the query lists, which can only be the ones that no mix has.'
}

// kind_command is the command that lists a kind, such as "turnip mixes". It
// also sets the fields of sets on what the query lists.
fn kind_command(kind Kind, sets []SetArg) cli.Command {
	mut flags := [
		cli.Flag{
			flag:          .string
			name:          'db'
			description:   'The database file.'
			default_value: [default_db_path]
		},
	]
	flags << cli.Flag{
		flag:        .bool
		name:        'remove'
		description: remove_descriptions[kind.name] or { '' }
	}
	if kind.name == 'labels' {
		flags << cli.Flag{
			flag:        .bool
			name:        'force'
			description: 'With -remove, take a label away from the tracks that have it first, which writes their cue sheets.'
		}
		flags << cli.Flag{
			flag:        .bool
			name:        'clean-parents'
			description: 'Take the parent away from each label that a tracklist has with it, such as "ARMIND (ARMADA)", which writes the cue sheets that have them.'
		}
		flags << cli.Flag{
			flag:        .bool
			name:        'dry-run'
			description: 'With --clean-parents, only show what would be changed, without changing anything.'
		}
	}
	if kind.name == 'mixes' {
		flags << cli.Flag{
			flag:        .bool
			name:        'dry-run'
			description: 'With --write-tags, only show what would be written, without writing any file.'
		}
		flags << cli.Flag{
			flag:        .bool
			name:        'write-tags'
			description: 'Write the tags of the file of each mix from what the mix has (its fields that start with mix_, such as mix_title), as the settings of 1001Tracklists say each tag is written (-set-1001tracklists-file_FIELD, which is not written when -set-1001tracklists-file_FIELD-enabled is false). Nothing of the mix itself is changed.'
		}
	}
	writes_files := kind.writes_files()
	if writes_files {
		flags << cli.Flag{
			flag:        .bool
			name:        'organize'
			description: 'After the file of each mix is written, move it to where it goes in the root directory, as turnip organize does. It fails if the root directory is not set or the file can not be moved.'
		}
	}

	return cli.Command{
		name:        kind.name
		usage:       '[query] [-set-FIELD=value...]'
		description: 'List the ${kind.name}, one per line. The query is a SELECT that is run as it is, such as "SELECT ${kind.cli_fields#[1..3].join(', ')} FROM ${kind.name}", or an expression (such as "${kind.column('loved')}") that only the ${kind.name} it is true of are listed by, with the usual fields. The fields are shown by: turnip ${kind.name} -help. With -set-FIELD=value (such as -set-loved=true) that field of each of the ${kind.name} is set first.'
		flags:       flags
		execute:     fn [kind, sets, writes_files] (cmd cli.Command) ! {
			db_path := cmd.flags.get_string('db')!
			move_files := writes_files && cmd.flags.get_bool('organize')!
			if move_files {
				if sets.len == 0 {
					return error('--organize moves the files that -set- changes, the files are moved without changing them by: turnip organize')
				}
				// Nothing is changed if nothing can be moved.
				new_organizer(db_path)!
			}
			if kind.name == 'labels' {
				clean := cmd.flags.get_bool('clean-parents')!
				dry_run := cmd.flags.get_bool('dry-run')!
				if dry_run && !clean {
					return error('--dry-run is only with --clean-parents')
				}
				if clean {
					if cmd.args.len > 0 || sets.len > 0 || cmd.flags.get_bool('remove')! {
						return error('--clean-parents is of every label, and can not be with a query, -set- or -remove')
					}
					cleanup, writes := clean_label_parents(db_path, dry_run)!
					for line in parent_cleanup_lines(cleanup, writes, dry_run) {
						println(line)
					}
					if dry_run {
						println('This was a dry run, so nothing was changed.')
					}
					if writes.failed.len > 0 {
						exit(1)
					}
					return
				}
			}
			check_given(cmd.args.join(' '))!
			check_changes_all(kind, cmd.args, sets.len > 0, cmd.flags.get_bool('remove')!)!
			if kind.name == 'mixes' && cmd.flags.get_bool('write-tags')! {
				if sets.len > 0 {
					return error('--write-tags writes the tags from the mix, and can not be with -set-')
				}
				keys := kind.find_keys(db_path, cmd.args)!
				if cmd.flags.get_bool('dry-run')! {
					for key in keys {
						println('${key}: ${mapped_tag_sets(db_path, key)!.map(setting_arg(it.field, it.value)).join(' ')}')
					}
					println('${keys.len} ${if keys.len == 1 { kind.one } else { kind.name }} would be written')
					return
				}
				mut progress := &Progress{
					label: 'Writing'
				}
				written := write_tags(db_path, keys, fn [mut progress] (done int, total int) {
					progress.print(done, total)
				}) or {
					progress.end()
					return err
				}
				progress.end()
				for line in written {
					println(line)
				}
				println('${keys.len} ${if keys.len == 1 { kind.one } else { kind.name }} written')
				return
			}
			if sets.len == 0 && !cmd.flags.get_bool('remove')! {
				print_result(kind, run_query(db_path, kind.command_query(cmd.args))!)
				return
			}
			if cmd.flags.get_bool('remove')! {
				result := run_query(db_path, kind.command_query(cmd.args))!
				if sets.len > 0 {
					return error('-remove can not be with -set-, as what is removed can not be set')
				}
				keys := result_keys(result, kind.key)!
				print_result(kind, result)
				force := kind.name == 'labels' && cmd.flags.get_bool('force')!
				n := remove_kind(db_path, kind, keys, force)!
				println('removed ${n} of ${keys.len}')
				return
			}
			// What is set only needs its key (see find_keys).
			keys := kind.find_keys(db_path, cmd.args)!
			mut progress := &Progress{
				label: 'Updating'
			}
			now := set_kind(db_path, kind, keys, sets,
				organize: move_files
				progress: fn [mut progress] (done int, total int) {
					progress.print(done, total)
				}
			) or {
				progress.end()
				return err
			}
			// What they are now, in the same order. The query isn't run again, as
			// it may not list them any more.
			print_result(kind, rows_with_keys(run_query(db_path, kind.keys_query(now))!,
				kind.key, now))
			println('')
			println('${keys.len} ${if keys.len == 1 { kind.one } else { kind.name }} changed')
		}
	}
}

// check_changes_all is an error for setting or removing without a query, which
// would be every one of a kind, such as from a shell variable that is empty
// ("turnip mixes "$q" -set-..."). All of them are changed with the query TRUE.
fn check_changes_all(kind Kind, args []string, sets bool, remove bool) ! {
	if args.join(' ').trim_space() != '' || !(sets || remove) {
		return
	}
	what, does := if remove { '-remove', 'remove' } else { '-set-', 'change' }

	return error('${what} without a query would ${does} every one of the ${kind.name}, use the query TRUE for all of them: turnip ${kind.name} TRUE ${what}...')
}

// rows_with_keys is a result with only the rows that have one of the keys in a
// column, in the order of the keys.
fn rows_with_keys(result QueryResult, column string, keys []string) QueryResult {
	i := result.index(column)
	if i < 0 {
		return result
	}
	mut rows := [][]Cell{}
	for key in keys {
		rows << result.rows.filter(it[i].text == key)
	}

	return QueryResult{
		columns: result.columns
		rows:    rows
	}
}
