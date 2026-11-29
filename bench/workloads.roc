app [target] {
	star: platform "../../roc-fuzz/platform/main.roc",
	weaver: "../package/main.roc",
}

import star.Bench
import star.Star
import weaver.Cli
import weaver.Opt
import weaver.Param
import weaver.SubCmd

# What parsing a command line costs, and how that cost grows with the length
# of the command line and with the size of the CLI being parsed.
#
#     roc build --debug bench/workloads.roc --output=weaver-bench
#     ./weaver-bench bench
#     ./weaver-bench bench 'options x arguments' --agent
#
# Each option walks every remaining argument, so a CLI's parsing cost is
# roughly its number of options times the number of arguments: the workloads
# grow one of those at a time, then both together.

Config : {
	verbose : U64,
	force : Bool,
	alpha : U64,
	beta : Try(Dec, [NoValue]),
	level : Try(I64, [NoValue]),
	name : Str,
	tags : List(Str),
	input : Str,
	output : Try(Str, [NoValue]),
	rest : List(Str),
}

Outcome(data) : Try(data, [Help(Str), Version(Str), InvalidUsage(Str)])

## A CLI of ordinary size: eight options and three parameters.
typical : Cli.CliParser(Config)
typical =
	Cli.assert_valid(
		Cli.finish(
			{
				verbose: Opt.count({ short: "v", long: "verbose", help: "Say more." }),
				force: Opt.flag({ short: "f", long: "force", help: "Do it anyway." }),
				alpha: Opt.u64({ short: "a", long: "alpha", help: "Alpha level.", default: Value(7) }),
				beta: Opt.maybe_dec({ short: "b", long: "beta", help: "Beta level." }),
				level: Opt.maybe_i64({ short: "l", long: "level", help: "Signed level." }),
				name: Opt.str({ short: "", long: "name", help: "Who to greet.", default: Value("anon") }),
				tags: Opt.str_list({ short: "t", long: "tag", help: "A tag; repeatable." }),
				input: Param.str({ name: "input", help: "The input.", default: NoDefault }),
				output: Param.maybe_str({ name: "output", help: "The output." }),
				rest: Param.str_list({ name: "rest", help: "Everything else." }),
			}.Cli,
			{
				name: "typical",
				version: "v1.0.0",
				authors: ["Bench <bench@example.com>"],
				description: "A command line parser of ordinary size.",
				text_style: Plain,
			},
		),
	)

parse : Cli.CliParser(data), List(Str) -> Outcome(data)
parse = |cli, args| Cli.parse_or_display_message(cli, args, |arg| Utf8(arg))

## A short summary of an outcome, so the result handed back is small.
summary : Outcome(data) -> U64
summary = |outcome|
	match outcome {
		Ok(_) => 0
		Err(Help(text)) => text.count_utf8_bytes()
		Err(Version(text)) => text.count_utf8_bytes()
		Err(InvalidUsage(text)) => text.count_utf8_bytes()
	}

numbered : U64, (U64 -> a) -> List(a)
numbered = |n, item| {
	var $items = List.with_capacity(n)
	var $i = 0
	while $i < n {
		$items = $items.append(item($i))
		$i = $i + 1
	}
	$items
}

option_name : U64 -> Str
option_name = |i| "option-${i.to_str()}"

## `n` optional string options named `--option-0` to `--option-N`, followed by
## a list of parameters.
wide_builder = |n| {
	first = Cli.map(Opt.maybe_str({ short: "", long: option_name(0), help: "Option 0." }), |value| [value])
	options =
		numbered(n - 1, |i| i + 1).fold(
			first,
			|builder, i|
				Cli.map2(
					builder,
					Opt.maybe_str({ short: "", long: option_name(i), help: "Option ${i.to_str()}, with a help text of ordinary length." }),
					|values, value| values.append(value),
				),
		)

	Cli.map2(options, Param.str_list({ name: "files", help: "The files." }), |values, files| { values, files })
}

wide_config = {
	name: "wide",
	version: "v1.0.0",
	authors: ["Bench <bench@example.com>"],
	description: "A command line parser with very many options.",
	text_style: Plain,
}

## A CLI with `n` options.
wide : U64 -> Cli.CliParser({ values : List(Try(Str, [NoValue])), files : List(Str) })
wide = |n| Cli.assert_valid(Cli.finish(wide_builder(n), wide_config))

## A CLI with `n` subcommands, each with one flag and one parameter.
commands : U64 -> Cli.CliParser({ force : Bool, command : Try({ index : U64, quiet : Bool, file : Try(Str, [NoValue]) }, [NoSubcommand]) })
commands = |n| {
	subcommands = numbered(
		n,
		|i|
			SubCmd.finish(
				{
					quiet: Opt.flag({ short: "q", long: "quiet", help: "Say less." }),
					file: Param.maybe_str({ name: "file", help: "The file." }),
				}.Cli,
				{
					name: "command-${i.to_str()}",
					description: "Subcommand ${i.to_str()}.",
					mapper: |{ quiet, file }| { index: i, quiet, file },
				},
			),
	)

	Cli.assert_valid(
		Cli.finish(
			{
				force: Opt.flag({ short: "f", long: "force", help: "Do it anyway." }),
				command: SubCmd.optional(subcommands),
			}.Cli,
			{
				name: "commands",
				version: "v1.0.0",
				authors: [],
				description: "A command line parser with very many subcommands.",
				text_style: Plain,
			},
		),
	)
}

target = Star.suite([
	# One argument, the whole command line, as a user would type it.
	Bench.scenario({
		name: "typical command line",
		setup: || ["-vvf", "--alpha=3", "-b", "1.5", "--name", "ada", "-t", "x", "--tag=y", "in.txt", "out.txt", "a", "b"],
		run: |args| summary(parse(typical, args)),
	}),
	Bench.scenario({
		name: "typical help page",
		setup: || ["--help"],
		run: |args| summary(parse(typical, args)),
	}),
	# The length of the command line, with the CLI fixed.
	Bench.workload({
		name: "positional arguments",
		sizes: [256, 512, 1024, 2048, 4096],
		setup: |n| ["in.txt"].concat(numbered(n, |i| "file-${i.to_str()}.txt")),
		run: |args| summary(parse(typical, args)),
	}),
	Bench.workload({
		name: "repeated option",
		sizes: [256, 512, 1024, 2048, 4096],
		setup: |n| numbered(n, |i| "--tag=t${i.to_str()}").append("in.txt"),
		run: |args| summary(parse(typical, args)),
	}),
	Bench.workload({
		name: "short flag cluster",
		sizes: [256, 512, 1024, 2048, 4096],
		setup: |n| ["-${Str.repeat("v", n)}", "in.txt"],
		run: |args| summary(parse(typical, args)),
	}),
	Bench.workload({
		name: "long option value",
		sizes: [1024, 4096, 16384, 65536],
		setup: |n| ["--name=${Str.repeat("a", n)}", "in.txt"],
		run: |args| summary(parse(typical, args)),
	}),
	Bench.workload({
		name: "unknown option at the end",
		sizes: [256, 512, 1024, 2048, 4096],
		setup: |n| ["in.txt"].concat(numbered(n, |i| "file-${i.to_str()}.txt")).append("--unknown"),
		run: |args| summary(parse(typical, args)),
	}),
	Bench.workload({
		name: "missing value at the end",
		sizes: [256, 512, 1024, 2048, 4096],
		setup: |n| ["in.txt"].concat(numbered(n, |i| "file-${i.to_str()}.txt")).append("--alpha"),
		run: |args| summary(parse(typical, args)),
	}),
	# The size of the CLI, with the command line short.
	Bench.workload({
		name: "declare and validate options",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| n,
		run: |n| wide(n).config.options.len(),
	}),
	Bench.workload({
		name: "options, none given",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| { cli: wide(n), args: ["a.txt", "b.txt"] },
		run: |{ cli, args }| summary(parse(cli, args)),
	}),
	Bench.workload({
		name: "help page for many options",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| { cli: wide(n), args: ["--help"] },
		run: |{ cli, args }| summary(parse(cli, args)),
	}),
	Bench.workload({
		name: "unknown option among many",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| { cli: wide(n), args: ["a.txt", "--unknown"] },
		run: |{ cli, args }| summary(parse(cli, args)),
	}),
	# Both at once: `n` options, each given once.
	Bench.workload({
		name: "options x arguments",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| { cli: wide(n), args: numbered(n, |i| "--${option_name(i)}=v").append("a.txt") },
		run: |{ cli, args }| summary(parse(cli, args)),
	}),
	Bench.workload({
		name: "subcommands, call the last",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| { cli: commands(n), args: ["-f", "command-${(n - 1).to_str()}", "-q", "x.txt"] },
		run: |{ cli, args }| summary(parse(cli, args)),
	}),
	Bench.workload({
		name: "help page for many subcommands",
		sizes: [32, 64, 128, 256, 512],
		setup: |n| { cli: commands(n), args: ["--help"] },
		run: |{ cli, args }| summary(parse(cli, args)),
	}),
])
