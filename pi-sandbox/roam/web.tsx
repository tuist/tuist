// The plugin on the page: the kind's look, its make form and Settings, and the texts.
import { defineFacet, Translations } from "@earendil-works/pi-roam/v1";
import { ComputerIcon, thingPage } from "@earendil-works/pi-roam/v1/web";
import { TuistSandbox } from "./contract.ts";
import { messages } from "./messages.ts";
import { SandboxMake } from "./sandbox-make.tsx";
import { SandboxSettings, SandboxStatus, SETTINGS_READ } from "./sandbox-settings.tsx";

export default defineFacet((_host, self) => {
	thingPage(self, TuistSandbox, {
		title: messages.message("sandbox"),
		icon: ComputerIcon,
		views: [],
		configuration: true,
		make: { component: SandboxMake },
		settings: { component: SandboxSettings, read: SETTINGS_READ },
		status: { component: SandboxStatus, read: SETTINGS_READ },
	});
	self.contribute(Translations, messages.translations);
});
