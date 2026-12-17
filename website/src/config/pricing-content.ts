import { paceCheckoutURL, paceCheckoutIsMailto, studioInterestURL } from "./commerce";
export const paceBundlePrice = 29;

export const tiers = [
  {
    name: "Try",
    price: "Free",
    cadence: "",
    blurb:
      "Start with Apple Foundation Models on a compatible Mac. The free preview already includes local model controls in Settings → Models.",
    cta: { label: "Download Pace", href: "/download" },
    features: [
      "Apple Foundation Models planner (in-process, zero install)",
      "Push-to-talk voice loop with on-device ASR + TTS",
      "Local vision controls and optional LM Studio connection",
      "Action executor — clicks, typing, app/URL opens, calendar, reminders",
      "Meeting notes (pinned local, on-device synthesis)",
      "Thread + episodic memory, screen-watch & app-usage journals",
      "Recipe library + teachable skills",
      "MCP stdio tool bridge (you host the servers)",
    ],
    limits: [
      "Optional models download separately from the app",
      "Apple Intelligence and macOS 26 required for Apple Foundation Models",
    ],
  },
  {
    name: "Pace",
    price: `$${paceBundlePrice}`,
    cadence: "one-time",
    blurb:
      "The one-time purchase supports the current release and its local model bundle. Email before paying to confirm any differences from the preview, delivery and payment details.",
    cta: { label: `${paceCheckoutIsMailto ? "Email to buy Pace" : "Buy Pace"} — $${paceBundlePrice}`, href: paceCheckoutURL, email: paceCheckoutIsMailto ? "purchase" : undefined },
    features: [
      "Qwen3-4B planner via MLX, without LM Studio",
      "Qwen3-VL-4B for screen reading",
      "Experimental Qwen3 text-to-speech and Kokoro-82M sidecar",
      "WhisperKit ASR scaffold (opt-in)",
      "Sparkle app-update support",
    ],
    limits: [
      "Apple Silicon and macOS 26 or later. The local model bundle requires at least 16 GB RAM (32 GB for bf16).",
      "Model downloads are separate from the installer. Allow about 8 GB for the bf16 planner, 2.5 GB for vision and 250 MB for embeddings. Qwen3 speech assets can exceed 1 GB.",
    ],
  },
  {
    name: "Studio (planned)",
    price: "$5",
    cadence: "/month",
    blurb:
      "A proposed managed-routing convenience for people who do not want to configure Composio themselves. It is not available for purchase yet.",
    cta: { label: "Get Studio updates", href: studioInterestURL, email: "studio" },
    features: [
      "Everything in Pace, plus:",
      "Planned managed Composio routing",
      "Planned connector setup and authentication",
      "Price target: $5/month when available",
    ],
    limits: [
      "Not live and not currently sold",
      "Today's Composio integration uses your own API key",
      "Off-device tool calls route through Composio when you enable it",
    ],
  },
];

export const checkoutText = paceCheckoutIsMailto
  ? `Email ${paceCheckoutURL.slice("mailto:".length).split("?")[0]} with your Mac model to confirm the details before paying. Opening the email does not place an order.`
  : "The configured hosted checkout is live.";
