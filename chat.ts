// Simple UI's half inside omp: a menu beside the model with the most useful commands, said in plain
// words, so that nobody has to know or type them. host.luau copies this file to omp's extensions
// with the user's language filled in, so changes go in the plugin's chat.ts.
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";
import { jsx } from "@oh-my-pi/pi-tui/jsx-runtime";

/**
 * One of omp's commands with what it does. `ask` is the question for one that needs something said,
 * and `hint` an answer to it. `needs` is what the chat must have for it to do anything. Those used
 * less are under `more`.
 */
type Command = {
	name: string;
	label: string;
	icon: string;
	ask?: string;
	hint?: string;
	needs?: "messages" | "failure";
	more?: boolean;
};
/**
 * What one can do, and the key, symbol or word for it. Chosen in the list, `press` is pressed,
 * `command` run or `say` sent. With `ask`, its answer is sent after `say`, a word omp looks for in a
 * message; with `next` too, it asks until there is no more and sends a list, which omp does in order.
 * A new chat shows one of those marked `start`.
 */
type Tip = {
	label: string;
	key: string;
	press?: string[];
	command?: string;
	say?: string;
	ask?: string;
	hint?: string;
	next?: string;
	needs?: "messages";
	start?: boolean;
};
const WORDS: { more: string; commands: Command[]; tips: Tip[]; in_menu: string; in_more: string; inference: string } =
	JSON.parse("WORDS");
const COMMANDS = WORDS.commands;
const PLACE = new Map(COMMANDS.map(({ name }, index) => [name, index]));

type Has = { messages: boolean; failure: boolean };

const isCommand = (text: string) => /^\/\S*$/.test(text);

/** omp has assistants mark what they haven't checked, always in English. Code stays as it is. */
const translate = (text: string) =>
	text
		.split(/(^[ \t]*```[\s\S]*?(?:^[ \t]*```|$(?![\s\S])))/m)
		.map((part, index) => (index % 2 ? part : part.replaceAll("[INFERENCE]", `[${WORDS.inference}]`)))
		.join("");

/** What the chat on screen has, for the commands that need it. */
function look(ctx: ExtensionContext): Has {
	let last: { role: string; stopReason?: string } | undefined;
	for (const entry of ctx.sessionManager.getBranch()) {
		if (entry.type === "message") last = entry.message;
	}
	return { messages: last !== undefined, failure: last?.stopReason === "error" || last?.stopReason === "aborted" };
}

export default function simpleUi(pi: ExtensionAPI) {
	const first = WORDS.tips.filter(({ start }) => start);
	const tip = first[Math.floor(Math.random() * first.length)];
	let restoring: NodeJS.Timeout | undefined;
	let has: Has = { messages: false, failure: false };

	const available = ({ needs }: Pick<Command, "needs">) => !needs || has[needs];
	const press = (...keys: string[]) =>
		pi.exec(process.env.TERN_EXE ?? "tern", ["send", process.env.TERN_PANE ?? "@focused", "keys", ...keys]);

	/** Every tip and what is in the menu, in a list that is searched by typing. */
	async function showTips(ctx: ExtensionContext, title: string) {
		const list: Tip[] = WORDS.tips.filter(tip =>
			available(tip.command ? COMMANDS[PLACE.get(tip.command)!] : tip),
		);
		for (const command of COMMANDS) {
			if (command.name === "tips" || !available(command) || list.some(tip => tip.command === command.name)) continue;
			list.push({ label: command.label, key: command.more ? WORDS.in_more : WORDS.in_menu, command: command.name });
		}
		const label = await ctx.ui.select(
			title,
			list.map(({ label, key }) => ({ label, description: key })),
		);
		const chosen = list.find(tip => tip.label === label);
		if (chosen?.command) await run(ctx, COMMANDS[PLACE.get(chosen.command)!]);
		else if (chosen?.press) await press(...chosen.press);
		else if (chosen?.say) await say(ctx, chosen);
	}

	async function say(ctx: ExtensionContext, { say, ask, hint, next }: Tip) {
		const wanted: string[] = [];
		while (ask) {
			const answer = (await (wanted.length > 0 ? ctx.ui.input(next!) : ctx.ui.input(ask, hint)))?.trim();
			// Cancelled, or nothing said to begin with.
			if (answer === undefined || (!answer && wanted.length === 0)) return;
			if (answer) wanted.push(answer);
			if (!answer || !next) break;
		}
		if (!next) return send(ctx, [say, ...wanted].join(" "));
		await send(ctx, wanted.length > 1 ? `${say} ${wanted.map((one, at) => `${at + 1}. ${one}`).join("\n")}` : wanted[0]);
	}

	async function run(ctx: ExtensionContext, { name, label, ask, hint }: Command) {
		if (name === "tips") return showTips(ctx, label);
		let line = `/${name}`;
		if (ask) {
			const answer = (await ctx.ui.input(ask, hint))?.trim();
			if (!answer) return;
			line += ` ${answer}`;
		}
		await send(ctx, line);
	}

	async function send(ctx: ExtensionContext, line: string) {
		const draft = ctx.ui.getEditorText();
		ctx.ui.setEditorText(line);
		// Extensions can't run omp's own commands: it is sent as if typed.
		await press("Enter");
		if (!draft) return;
		clearInterval(restoring);
		restoring = setInterval(() => {
			if (ctx.ui.getEditorText() !== "") return;
			clearInterval(restoring);
			ctx.ui.setEditorText(draft);
		}, 200);
	}

	function show(ctx: ExtensionContext) {
		const rows = (wanted: (command: Command) => unknown) =>
			COMMANDS.filter(command => available(command) && wanted(command)).map(
				({ name, label, icon }) => ({ id: name, label, icon }),
			);
		const forThis = rows(({ needs, more }) => needs && !more);
		const items = [
			...forThis,
			...(forThis.length > 0 ? ["-"] : []),
			...rows(({ needs, more }) => !needs && !more),
			{ id: "more", label: WORDS.more, icon: "more", items: rows(({ more }) => more) },
		];
		ctx.ui.setWidget(
			"simple-ui",
			() =>
				jsx("row", {
					role: "simple-ui.more",
					children: jsx("menu", {
						icon: "more",
						items,
						onAction: (name: string) => run(ctx, COMMANDS[PLACE.get(name)!]),
					}),
				}),
			{ placement: "belowEditor" },
		);
		ctx.ui.setWidget(
			"simple-ui-tip",
			has.messages ? undefined : () => jsx("text", { role: "simple-ui.tip", text: `${tip.label}: ${tip.key}`, wrap: "word" }),
			{ placement: "belowEditor" },
		);
	}

	function refresh(_event: unknown, ctx: ExtensionContext) {
		if (!ctx.hasUI) return;
		const now = look(ctx);
		if (now.messages === has.messages && now.failure === has.failure) return;
		has = now;
		show(ctx);
	}

	pi.on("session_start", (_event, ctx) => {
		if (!ctx.hasUI) return;
		has = look(ctx);
		show(ctx);
		// omp's list of commands is technical, and what is useful of it is in the menu. A command
		// typed whole still works.
		ctx.ui.addAutocompleteProvider(current => {
			const own: Partial<typeof current> = {
				getSuggestions: async (lines, line, col, signal, onPartial) =>
					line === 0 && isCommand(lines[0].slice(0, col))
						? null
						: current.getSuggestions(lines, line, col, signal, onPartial),
				trySyncSlashCompletion: text => (isCommand(text) ? null : (current.trySyncSlashCompletion?.(text) ?? null)),
			};
			return new Proxy(current, {
				get(target, key) {
					const value = Reflect.get(own, key) ?? Reflect.get(target, key);
					return typeof value === "function" ? value.bind(target) : value;
				},
			});
		});
	});
	// omp takes the widgets away with the session they were in.
	pi.on("session_switch", (_event, ctx) => {
		if (!ctx.hasUI) return;
		has = look(ctx);
		show(ctx);
	});
	pi.on("assistant_message", ({ message }) => {
		const content = message.content.map(block =>
			block.type === "text" ? { ...block, text: translate(block.text) } : block,
		);
		return { content };
	});
	pi.on("session_branch", refresh);
	pi.on("session_tree", refresh);
	pi.on("message_end", refresh);
	pi.on("agent_end", refresh);
}
