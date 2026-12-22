// The plugin on the server: the machine kind over its store, its connector, the workers' targets and the sign-in.
import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { MachineHosts } from "@earendil-works/pi-roam/v1/server/environments";
import { tuistConnector } from "./connector.ts";
import { tuistPlugin } from "./plugin.ts";
import { serveSandbox } from "./sandbox.ts";
import { serveSignIn } from "./sign-in.ts";
import { SandboxStore, serveStore } from "./store.ts";
import { serveTargets } from "./targets.ts";

export default defineFacet((host) => {
	serveStore(host);
	serveSandbox(host);
	serveTargets(host);
	serveSignIn(host);
	contribute(host, tuistPlugin.id("connector"), (self) => {
		self.contribute(MachineHosts, tuistConnector(self.get(SandboxStore, {})));
	});
});
