module main

import cli
import os

const default_db_path = 'db.turnip'

fn main() {
	// The arguments that set a field (such as -set-love=true) are not flags of
	// a command, as the field is in the name.
	args, sets := take_set_args(os.args) or {
		eprintln('error: ${err.msg()}')
		exit(1)
	}
	if sets.len > 0 && (args.len < 2 || args[1] != 'mixes') {
		eprintln('error: -set-${sets[0].field} is only for: turnip mixes')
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
				description: 'Scan files and directories for audio files and add them to the database.'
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
				]
				execute:     fn (cmd cli.Command) ! {
					db_path := cmd.flags.get_string('db')!
					paths := if cmd.args.len > 0 { cmd.args } else { ['.'] }
					stats := sync(db_path, paths, cmd.flags.get_bool('force')!)!
					println('${stats.added} added, ${stats.updated} updated, ${stats.unchanged} unchanged, ${stats.failed} failed')
					println('${stats.cues} cue sheets with ${stats.tracks} tracks, ${stats.cues_skipped} skipped')
					if stats.failed > 0 {
						exit(1)
					}
				}
			},
			cli.Command{
				name:        'mixes'
				usage:       '[filter...] [-set-FIELD=value...]'
				description: 'List the mixes that match the filter (or all of them), one per line. With -set-FIELD=value (such as -set-love=true or -set-title=...) that field of each of them is set first.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn [sets] (cmd cli.Command) ! {
					db_path := cmd.flags.get_string('db')!
					filter := parse_filter(cmd.args, mix_filter)!
					mixes := find_mixes(db_path, filter)!
					if sets.len == 0 {
						print_mixes(mixes)
						return
					}
					print_mixes(set_mixes(db_path, mixes, sets)!)
					println('')
					println('${mixes.len} ${if mixes.len == 1 { 'mix' } else { 'mixes' }} changed')
				}
			},
			cli.Command{
				name:        'tracklists'
				usage:       '[filter...]'
				description: 'List the tracks of the tracklists that match the filter (or all of them), one per line.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					filter := parse_filter(cmd.args, tracklist_filter)!
					print_tracklists(find_tracklists(cmd.flags.get_string('db')!, filter)!)
				}
			},
			cli.Command{
				name:        'tracks'
				usage:       '[filter...]'
				description: 'List the tracks that match the filter (or all of them), one per line.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					filter := parse_filter(cmd.args, track_filter)!
					tracks := find_tracks(cmd.flags.get_string('db')!, filter)!
					print_tracks(tracks)
				}
			},
			cli.Command{
				name:        'artists'
				usage:       '[filter...]'
				description: 'List the artists that match the filter (or all of them), one per line.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					filter := parse_filter(cmd.args, artist_filter)!
					artists := find_artists(cmd.flags.get_string('db')!, filter)!
					print_artists(artists)
				}
			},
			cli.Command{
				name:        'groupings'
				usage:       '[filter...]'
				description: 'List the groupings that match the filter (or all of them), one per line.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					filter := parse_filter(cmd.args, grouping_filter)!
					groupings := find_groupings(cmd.flags.get_string('db')!, filter)!
					print_groupings(groupings)
				}
			},
			cli.Command{
				name:        'genres'
				usage:       '[filter...]'
				description: 'List the genres that match the filter (or all of them), one per line.'
				flags:       [
					cli.Flag{
						flag:          .string
						name:          'db'
						description:   'The database file.'
						default_value: [default_db_path]
					},
				]
				execute:     fn (cmd cli.Command) ! {
					filter := parse_filter(cmd.args, genre_filter)!
					print_genres(find_genres(cmd.flags.get_string('db')!, filter)!)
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
	app.setup()
	app.parse(args)
}
