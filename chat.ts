// Simple UI's half inside omp: the list that opens on "/" starts with the most useful commands,
// said in plain words, and a button in the message box opens it. host.luau copies this file to
// omp's extensions with the user's language filled in, so changes go in the plugin's chat.ts.
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";
import { jsx } from "@oh-my-pi/pi-tui/jsx-runtime";

/** The button's name and tooltip, and each command with what it does, in the order to show them. */
type Words = { button: string; commands: [name: string, label: string][] };
const WORDS: Words = JSON.parse("WORDS");

/** Those that need something said after them. */
const UNFINISHED: Record<string, true> = { omfg: true, btw: true };
const PLACE = new Map(WORDS.commands.map(([name], index) => [name, index]));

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
			if (index !== undefined && plain(WORDS.commands[index][1]).includes(query)) items.set(item.value, item);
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
			ours[index] = { ...item, label: WORDS.commands[index][1], description: detail, nativeDetail: detail };
		}
	}
	return { items: [...ours.filter(Boolean), ...others], prefix: found?.prefix ?? typed };
}

export default function simpleUi(pi: ExtensionAPI) {
	let restoring: NodeJS.Timeout | undefined;
	let picked: { name: string; at: number } | undefined;

	// What was half written comes back once the command is sent or the slash is deleted.
	function restore(ctx: ExtensionContext, draft: string) {
		clearInterval(restoring);
		restoring = setInterval(() => {
			if (ctx.ui.getEditorText() !== "") return;
			clearInterval(restoring);
			ctx.ui.setEditorText(draft);
		}, 200);
	}
	async function open(ctx: ExtensionContext) {
		const draft = ctx.ui.getEditorText();
		if (draft.startsWith("/")) return;
		ctx.ui.setEditorText("");
		// The list opens for a slash that is typed, not for one put there.
		await pi.exec(process.env.TERN_EXE ?? "tern", ["send", process.env.TERN_PANE ?? "@focused", "text", "/"]);
		if (draft) restore(ctx, draft);
	}

	function show(ctx: ExtensionContext) {
		ctx.ui.setWidget(
			"simple-ui",
			() =>
				jsx("row", {
					role: "simple-ui.place",
					children: jsx("row", {
						role: "simple-ui.actions",
						gap: "xs",
						align: "center",
						actions: { click: "open" },
						onAction: () => open(ctx),
						children: [jsx("icon", { name: "slash" }), jsx("text", { text: WORDS.button })],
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
	// Enter on the list sends at once. One that needs more waits in the box for it instead.
	pi.on("input", (event, ctx) => {
		const name = event.text.trim().slice(1);
		if (!picked || picked.name !== name || !UNFINISHED[name] || Date.now() - picked.at > 1000) return;
		// The box is emptied after this returns.
		setTimeout(() => {
			const draft = ctx.ui.getEditorText();
			ctx.ui.setEditorText(`/${name} `);
			if (draft) restore(ctx, draft);
		}, 50);
		return { handled: true };
	});
	pi.on("session_switch", (_event, ctx) => {
		if (ctx.hasUI) show(ctx);
	});
}
