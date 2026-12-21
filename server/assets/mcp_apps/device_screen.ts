/**
 * Device screen card for `get_sandbox_screenshot`: the screenshot the tool
 * returns as image content, inside a rounded device frame.
 */
import "./device_screen.css";
import { el, explain, meta, mountCard, pageHeader } from "./shared";

interface Screenshot {
  target: "device" | "screen";
  device: string | null;
  mime_type: string;
  width: number;
  height: number;
}

mountCard({
  name: "Tuist device screen",
  errorTitle: "Couldn't capture the screen",
  render(result, { app, root }) {
    const shot = result.structuredContent as unknown as Screenshot;
    const image = result.content?.find((c) => c.type === "image");
    if (!image || !("data" in image)) return explain(root, "No screenshot", "The tool returned no image.");

    const img = el("img", {
      "data-part": "screen",
      alt: shot?.device ? `${shot.device} screen` : "Screen",
      src: `data:${image.mimeType};base64,${image.data}`,
    });
    const frame = el("div", { "data-part": "frame", "data-target": shot?.target ?? "device" }, [img]);

    root.dataset.state = "ready";
    root.replaceChildren(
      pageHeader(app, {
        title: shot?.device ?? "Sandbox screen",
        subtitle: shot ? [meta(`${shot.width} × ${shot.height}`, "device-mobile")] : [],
      }),
      el("div", { "data-part": "stage" }, [frame]),
    );
  },
});
