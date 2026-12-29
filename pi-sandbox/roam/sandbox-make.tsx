// The make form: sign in to Tuist when needed, then pick what the sandbox boots.
import { Text } from "@earendil-works/elanor-react";
import {
	ErrorLine,
	InputRow,
	type MakeProps,
	PickRow,
	RowList,
	RowNote,
	useAction,
	useHeld,
	useMakeState,
	useMe,
	useMessages,
} from "@earendil-works/pi-roam/v1/web";
import { useMemo, useState } from "react";
import type { SandboxInput } from "./contract.ts";
import { messages } from "./messages.ts";
import { TuistSignIn } from "./own.ts";
import { SignInButton, SignInWaiting, useTuistTab } from "./sign-in-button.tsx";

const SIGN_IN = ["signIn"] as const;

export function SandboxMake({ onState, blocked }: MakeProps<SandboxInput>) {
	const { t } = useMessages(messages);
	const me = useMe();
	const owner = me?.kind === "person" && me.owner;
	const hold = useHeld(TuistSignIn, owner ? {} : undefined, SIGN_IN);
	const held = hold.kind === "ready" ? hold.held : undefined;
	const starting = useAction(held);
	const [platform, setPlatform] = useState<SandboxInput["platform"]>("darwin");
	const [xcode, setXcode] = useState("");
	const [picked, setPicked] = useState<string>();
	const signIn = held?.data.signIn;
	const openTab = useTuistTab(signIn, starting.error !== undefined);
	const accounts = signIn?.kind === "signedIn" ? signIn.accounts : undefined;
	const account = accounts?.find((one) => one === picked) ?? accounts?.[0];
	const version = xcode.trim();
	const input = useMemo<SandboxInput | undefined>(() => {
		if (account === undefined) return undefined;
		if (platform === "linux" || version === "") return { account, platform };
		return /^[0-9]+(\.[0-9]+)*$/.test(version) ? { account, platform, xcodeVersion: version } : undefined;
	}, [account, platform, version]);
	const why =
		me !== undefined && !owner
			? t("ownerOnly")
			: accounts?.length === 0
				? t("noAccounts")
				: accounts !== undefined
					? t("xcodeHint")
					: t("signInFirst");
	const name = t("sandbox");
	useMakeState(
		onState,
		() => (input === undefined ? { kind: "missing", line: why, name } : { kind: "ready", input, name }),
		[input, why, name],
	);

	if (me !== undefined && !owner) return <Text>{t("ownerOnly")}</Text>;
	if (hold.kind === "failed") return <ErrorLine text={hold.error} />;
	if (signIn === undefined || signIn.kind === "checking") return <Text>{t("checking")}</Text>;
	switch (signIn.kind) {
		case "signedOut":
		case "failed":
			return (
				<SignInButton
					error={starting.error ?? (signIn.kind === "failed" ? signIn.why : undefined)}
					onPress={() => {
						openTab();
						starting.run((ctx) => held!.plain.start(ctx));
					}}
					pending={starting.pending}
				/>
			);
		case "waiting":
			return <SignInWaiting code={signIn.code} url={signIn.url} />;
		case "signedIn":
			return (
				<RowList>
					<PickRow<SandboxInput["platform"]>
						label={t("platform")}
						onPick={blocked ? undefined : setPlatform}
						options={[
							{ value: "darwin", label: t("macos") },
							{ value: "linux", label: t("linux") },
						]}
						value={platform}
					/>
					{platform === "darwin" ? (
						<InputRow description={t("xcodeHint")} label={t("xcode")} onChange={setXcode} value={xcode} />
					) : null}
					{account === undefined ? (
						<RowNote>{t("noAccounts")}</RowNote>
					) : (
						<PickRow
							label={t("account")}
							onPick={blocked ? undefined : setPicked}
							options={signIn.accounts.map((value) => ({ value, label: value }))}
							value={account}
						/>
					)}
					<RowNote>{t("billing")}</RowNote>
				</RowList>
			);
	}
}
