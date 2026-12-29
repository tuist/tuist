// "Sign in with Tuist": one press opens Tuist in a new tab, and the form goes on once the person approved there.
import { Button, InlineCode, Link, Stack, Text } from "@earendil-works/elanor-react";
import { ErrorLine, RowList, useMessages, ValueRow } from "@earendil-works/pi-roam/v1/web";
import { useEffect, useRef } from "react";
import { messages } from "./messages.ts";
import type { SignInState } from "./own.ts";

/**
 * Tuist's tab. A popup blocker allows only a tab opened in the click itself, so it opens blank and gets the address
 * once Tuist issued the code. It closes when the sign-in ends, which brings the person back to the form. The tab keeps
 * its opener, because a browser lets a page close a tab on another site only while that link exists. A page on the way
 * that cuts it (an identity provider may) leaves the tab open.
 */
export function useTuistTab(signIn: SignInState | undefined, refused: boolean): () => void {
	const tab = useRef<Window | null>(null);
	const url = signIn?.kind === "waiting" ? signIn.url : undefined;
	const ended = signIn?.kind === "signedIn" || signIn?.kind === "failed" || refused;
	useEffect(() => {
		if (url !== undefined && tab.current?.closed === false) tab.current.location.href = url;
	}, [url]);
	useEffect(() => {
		if (!ended) return;
		tab.current?.close();
		tab.current = null;
	}, [ended]);
	useEffect(() => () => tab.current?.close(), []);
	return () => {
		tab.current?.close();
		tab.current = window.open("about:blank", "_blank");
	};
}

export function SignInButton({
	error,
	pending,
	onPress,
}: {
	readonly error: string | undefined;
	readonly pending: boolean;
	readonly onPress: () => void;
}) {
	const { t } = useMessages(messages);
	return (
		<Stack align="start" gap="medium">
			<Text>{t("signInWhy")}</Text>
			<Button data-tuist-sign-in="" iconStart={<TuistMark />} onClick={onPress} pending={pending}>
				{t("signIn")}
			</Button>
			<ErrorLine text={error} />
		</Stack>
	);
}

/** Shown while Tuist waits for the approval. The link is the way there when the browser refused the tab. */
export function SignInWaiting({ code, url }: { readonly code: string; readonly url: string }) {
	const { t } = useMessages(messages);
	return (
		<Stack gap="medium">
			<Text>{t("waiting")}</Text>
			<RowList>
				<ValueRow control={<InlineCode>{code}</InlineCode>} description={t("codeHint")} label={t("code")} />
			</RowList>
			<Link data-tuist-open="" href={url} rel="noopener" target="_blank">
				{t("openTuist")}
			</Link>
		</Stack>
	);
}

function TuistMark() {
	return (
		<svg aria-hidden="true" fill="currentColor" height="16" viewBox="0 0 28 28" width="16">
			<path d="M14 28C13.987 27.9941 13.9747 27.9873 13.9616 27.976C13.6474 27.705 13.3807 24.5933 13.3075 24.0193C12.7908 19.7403 12.1308 15.4803 11.3288 11.2464C11.0425 9.74432 10.7479 8.24385 10.4451 6.74498C10.1864 5.45569 9.96718 4.28443 9.82802 2.97478C9.56263 0.477938 11.3874 0.136877 13.4518 0.0156154C13.6103 0.00678462 13.7958 0.000753846 14 0C14.2042 0.000753846 14.3897 0.00678462 14.5482 0.0156154C16.6126 0.136877 18.4375 0.477938 18.1721 2.97478C18.0328 4.28443 17.8136 5.45569 17.5549 6.74498C17.2522 8.24385 16.9575 9.74432 16.6712 11.2464C15.8692 15.4803 15.2092 19.7403 14.6925 24.0193C14.6193 24.5933 14.3526 27.705 14.0384 27.976C14.0253 27.9873 14.013 27.9941 14 28Z" />
			<path d="M6.08117 2.95702C7.03362 2.84189 7.48009 3.55654 7.80498 4.33375C8.13622 5.12572 8.40344 5.96874 8.65449 6.79065C8.96374 7.79488 9.25823 8.80363 9.53784 9.8168C10.8233 14.391 11.8864 19.0263 12.7233 23.7053C12.8517 24.4162 12.9759 25.1277 13.0959 25.8399C13.2057 26.4952 13.3296 27.2089 13.3366 27.8697C12.8655 27.5603 12.5927 26.7536 12.3653 26.235C12.1422 25.7282 11.9166 25.2229 11.6884 24.7187C11.4106 24.0492 11.0069 23.2362 10.6899 22.5822C9.12198 19.3449 7.26354 16.2592 5.13842 13.3644C4.54384 12.5493 3.92716 11.7507 3.28914 10.9699C2.72582 10.2672 1.92082 9.359 1.6245 8.52234C1.04448 6.88498 2.64012 5.19885 3.76321 4.21292C4.39498 3.65852 5.23759 3.09368 6.08117 2.95702Z" />
			<path d="M1.20692 11.805C1.4875 11.7833 1.76647 11.8967 1.99208 12.0577C2.55734 12.4611 3.08455 13.0048 3.55635 13.5097C7.03976 17.2376 9.68713 21.6799 11.9164 26.2621C12.1833 26.8111 12.4497 27.3713 12.6692 27.9408C12.3839 27.7999 12.1504 27.6459 11.8871 27.472C11.2045 27.0001 10.4699 26.4126 9.81325 25.8987C8.7585 25.0598 7.69363 24.2344 6.61872 23.4221C5.704 22.7362 4.78357 22.0586 3.85774 21.3884C2.12962 20.1364 0.900681 19.4396 0.321083 17.2054C-0.0136115 15.9155 -0.472051 12.2491 1.20692 11.805Z" />
			<path d="M26.7931 11.805C26.5125 11.7833 26.2335 11.8967 26.0079 12.0577C25.4427 12.4611 24.9155 13.0048 24.4436 13.5097C20.9602 17.2376 18.3129 21.6799 16.0836 26.2621C15.8167 26.8111 15.5503 27.3713 15.3308 27.9408C15.6161 27.7999 15.8496 27.6459 16.1129 27.472C16.7955 27.0001 17.5301 26.4126 18.1868 25.8987C19.2415 25.0598 20.3064 24.2344 21.3813 23.4221C22.296 22.7362 23.2164 22.0586 24.1423 21.3884C25.8704 20.1364 27.0993 19.4396 27.6789 17.2054C28.0136 15.9155 28.4721 12.2491 26.7931 11.805Z" />
			<path d="M21.9188 2.95702C20.9664 2.84189 20.5199 3.55654 20.195 4.33375C19.8638 5.12572 19.5966 5.96874 19.3455 6.79065C19.0363 7.79488 18.7418 8.80363 18.4622 9.8168C17.1767 14.391 16.1136 19.0263 15.2767 23.7053C15.1483 24.4162 15.0241 25.1277 14.9041 25.8399C14.7943 26.4952 14.6704 27.2089 14.6634 27.8697C15.1345 27.5603 15.4073 26.7536 15.6347 26.235C15.8578 25.7282 16.0834 25.2229 16.3116 24.7187C16.5894 24.0492 16.9931 23.2362 17.3101 22.5822C18.878 19.3449 20.7365 16.2592 22.8616 13.3644C23.4562 12.5493 24.0728 11.7507 24.7109 10.9699C25.2742 10.2672 26.0792 9.359 26.3755 8.52234C26.9555 6.88498 25.3599 5.19885 24.2368 4.21292C23.605 3.65852 22.7624 3.09368 21.9188 2.95702Z" />
		</svg>
	);
}
