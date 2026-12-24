// Simple UI's half inside omp: the list that opens on "/" starts with the most useful commands,
// said in plain words, and a menu beside the model has them too. host.luau copies this file to
// omp's extensions with the user's language filled in, so changes go in the plugin's chat.ts.
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";
import { jsx } from "@oh-my-pi/pi-tui/jsx-runtime";

/**
 * The menu's tooltip, and each command with what it does, in the order to show them. `ask` is the
 * question for one that needs something said, and `hint` an answer to it.
 */
type Command = { name: string; label: string; icon: string; detail?: string; ask?: string; hint?: string; listed?: boolean };
const WORDS: { menu: string; commands: Command[] } = JSON.parse("WORDS");
const COMMANDS = WORDS.commands;
const PLACE = new Map(COMMANDS.map(({ name }, index) => [name, index]));

type Item = { value: string; label: string; description?: string; nativeDetail?: string };
type Found = { items: Item[]; prefix: string };

const plain = (text: string) => text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

/** `found` with our commands first and named. `all` is every command, to look for what they do too. */
function inWords(found: Found | null, typed: string, all: () => Found | null): Found | null {
	const query = plain(typed.slice(1));
	const items = new Map((found?.items ?? []).map(item => [item.value, item]));
	if (query) {
		for (const item of all()?.items ?? []) {
			const index = PLACE.get(item.value);
			if (index !== undefined && plain(COMMANDS[index].label).includes(query)) items.set(item.value, item);
		}
	}
	if (items.size === 0) return found;
	const ours: Item[] = [];
	const others: Item[] = [];
	for (const item of items.values()) {
		const index = PLACE.get(item.value);
		if (index === undefined) others.push(item);
		else {
			const detail = `/${item.value}`;
			ours[index] = { ...item, label: COMMANDS[index].label, description: detail, nativeDetail: detail };
		}
	}
	return { items: [...ours.filter(Boolean), ...others], prefix: found?.prefix ?? typed };
}

export default function simpleUi(pi: ExtensionAPI) {
	let picked: { name: string; at: number } | undefined;
	let restoring: NodeJS.Timeout | undefined;

	async function run(ctx: ExtensionContext, { name, ask, hint }: Command) {
		let line = `/${name}`;
		if (ask) {
			const answer = (await ctx.ui.input(ask, hint))?.trim();
			if (!answer) return;
			line += ` ${answer}`;
		}
		const draft = ctx.ui.getEditorText();
		ctx.ui.setEditorText(line);
		// Extensions can't run omp's own commands: it is sent as if typed.
		await pi.exec(process.env.TERN_EXE ?? "tern", ["send", process.env.TERN_PANE ?? "@focused", "keys", "Enter"]);
		if (!draft) return;
		clearInterval(restoring);
		restoring = setInterval(() => {
			if (ctx.ui.getEditorText() !== "") return;
			clearInterval(restoring);
			ctx.ui.setEditorText(draft);
		}, 200);
	}

	function show(ctx: ExtensionContext) {
		const row = ({ name, label, icon, detail }: Command) => ({ id: name, label, icon, detail });
		ctx.ui.setWidget(
			"simple-ui",
			() =>
				jsx("row", {
					role: "simple-ui.more",
					children: jsx("menu", {
						icon: "more",
						title: WORDS.menu,
						items: [
							...COMMANDS.filter(command => command.detail).map(row),
							"-",
							...COMMANDS.filter(command => !command.detail && !command.listed).map(row),
						],
						onAction: (name: string) => run(ctx, COMMANDS[PLACE.get(name)!]),
					}),
				}),
			{ placement: "belowEditor" },
		);
	}

	pi.on("session_start", (_event, ctx) => {
		if (!ctx.hasUI) return;
		show(ctx);
		ctx.ui.addAutocompleteProvider(current => {
			const sync = (text: string) => current.trySyncSlashCompletion?.(text) ?? null;
			const own: Partial<typeof current> = {
				async getSuggestions(lines, line, col, signal, onPartial) {
					const found = await current.getSuggestions(lines, line, col, signal, onPartial);
					const typed = lines[line].slice(0, col);
					return line === 0 && /^\/\S*$/.test(typed) ? inWords(found, typed, () => sync("/")) : found;
				},
				applyCompletion(lines, line, col, item, prefix) {
					picked = { name: item.value, at: Date.now() };
					return current.applyCompletion(lines, line, col, item, prefix);
				},
				trySyncSlashCompletion: text => (/^\/\S*$/.test(text) ? inWords(sync(text), text, () => sync("/")) : sync(text)),
			};
			return new Proxy(current, {
				get(target, key) {
					const value = Reflect.get(own, key) ?? Reflect.get(target, key);
					return typeof value === "function" ? value.bind(target) : value;
				},
			});
		});
	});
	// Enter on the list sends at once. One that needs something said asks for it first.
	pi.on("input", (event, ctx) => {
		const name = event.text.trim().slice(1);
		const command = COMMANDS[PLACE.get(name) ?? -1];
		if (!command?.ask || picked?.name !== name || Date.now() - picked.at > 1000) return;
		// The box is emptied after this returns.
		setTimeout(() => void run(ctx, command), 50);
		return { handled: true };
	});
	pi.on("session_switch", (_event, ctx) => {
		if (ctx.hasUI) show(ctx);
	});
}
