// The hero headline: one message for people who are not developers. Containers and runners sit lower on the page.
export function HeroCopy() {
  return (
    <>
      <h1 id="hero-title" className="display mx-auto mt-3 max-w-[20ch] text-balance text-[clamp(2.4rem,5vw,4rem)] md:mx-0">
        AI that stays on your Mac. <br className="max-sm:hidden" />
        <em>Free, offline, private.</em>
      </h1>
      <p className="mx-auto mt-5 max-w-[48ch] text-[1.06rem] leading-relaxed text-muted md:mx-0">
        Chat with open models, ask about your PDFs and photos, and keep going with Wi-Fi off. No account. Nothing you type leaves your Mac.
      </p>
    </>
  );
}
