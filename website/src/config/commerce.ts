/**
 * Checkout URLs for the marketing site.
 *
 * Set `PUBLIC_PACE_CHECKOUT_URL` at Cloudflare Pages build time when a
 * hosted checkout exists. Until then, the mailto fallback is the current
 * manual purchase path; a product can be paid without pretending that an
 * automated checkout or in-app licence system exists.
 */
const bundleQuestion = [
  "Hi Sarthak,",
  "",
  "What does the $29 local model bundle add to the free preview on my Mac?",
  "Which files would I receive, and how would I install them?",
  "",
  "My Mac model is [model and year].",
].join("\r\n");

const paceMailtoCheckout =
  `mailto:hi@sarthakagrawal.dev?subject=Before%20I%20buy%20Pace%20(%2429)&body=${encodeURIComponent(bundleQuestion)}`;

export const studioInterestURL =
  "mailto:hi@sarthakagrawal.dev?subject=Pace%20Studio%20interest&body=Hi%20Sarthak%2C%20please%20let%20me%20know%20when%20Pace%20Studio%20is%20available.";

export const paceCheckoutURL =
  import.meta.env.PUBLIC_PACE_CHECKOUT_URL ?? paceMailtoCheckout;

export const paceCheckoutIsMailto = paceCheckoutURL.startsWith("mailto:");
