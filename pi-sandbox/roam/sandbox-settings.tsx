// The machine's Settings: which sandbox it is, and why it can't be reached when it can't.
import { InlineCode, Text } from "@earendil-works/elanor-react";
import {
	ErrorLine,
	RowList,
	RowNote,
	type ThingSettingsProps,
	useMessages,
	useWatch,
	ValueRow,
} from "@earendil-works/pi-roam/v1/web";
import { MachineSettingsExtras } from "@earendil-works/pi-roam/v1/web/environments";
import type { TuistSandbox } from "./contract.ts";
import { messages } from "./messages.ts";

export const SETTINGS_READ = ["status"] as const;

type Props = ThingSettingsProps<typeof TuistSandbox, typeof SETTINGS_READ>;

export function SandboxStatus({ held }: Props) {
	const { t } = useMessages(messages);
	return <Text>{held.data.status === "ready" ? t("ready") : t("unavailable")}</Text>;
}

export function SandboxSettings({ workspace, thing, held, readOnly }: Props) {
	const { t } = useMessages(messages);
	const sandbox = useWatch(held.can.manage?.sandbox);
	const problem = useWatch(held.can.manage?.problem);
	return (
		<>
			{sandbox === undefined ? null : (
				<>
					{held.data.status === "ready" ? null : <ErrorLine text={problem ?? undefined} />}
					<RowList>
						<ValueRow
							description={<InlineCode variant="plain">{sandbox.sandboxId}</InlineCode>}
							label={t("sandboxId")}
						/>
						<ValueRow label={t("account")} value={sandbox.account} />
						<RowNote>{t("billing")}</RowNote>
						<RowNote>{t("deleting")}</RowNote>
					</RowList>
				</>
			)}
			<MachineSettingsExtras machine={thing} readOnly={readOnly} workspace={workspace} />
		</>
	);
}
