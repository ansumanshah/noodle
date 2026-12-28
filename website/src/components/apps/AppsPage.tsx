import { type AppId, apps, intro } from './apps'
import './apps.css'

/** The four apps, one after the other. `self` is the app whose site this is. */
export function AppsPage({ self }: { self: AppId }) {
  return (
    <div className="apps-page">
      <header className="apps-head">
        <h1>{intro.title}</h1>
        <p>{intro.text}</p>
        <nav aria-label="Apps">
          {apps.map((app) => (
            <a key={app.id} href={`#${app.id}`}>
              <img src={app.icon} alt="" width={56} height={56} />
              {app.name}
            </a>
          ))}
        </nav>
      </header>
      <div className="apps-stack">
        {apps.map((app) => [
          // The panels stick, so the jump links aim at a mark that doesn't.
          <span key={`${app.id}-mark`} id={app.id} className="apps-mark" />,
          <section key={app.id} className={`apps-panel apps-${app.id}`} aria-labelledby={`${app.id}-name`}>
            <div className="apps-copy">
              <div className="apps-name">
                <img src={app.icon} alt="" width={44} height={44} />
                <h2 id={`${app.id}-name`}>{app.name}</h2>
                <span>{app.status}</span>
              </div>
              <p className="apps-line">{app.line}</p>
              <p className="apps-text">{app.text}</p>
              <ul>
                {app.facts.map((fact) => (
                  <li key={fact}>{fact}</li>
                ))}
              </ul>
              {app.id === self ? (
                <a className="apps-go" href="/">
                  {app.name} home
                </a>
              ) : app.site ? (
                <a className="apps-go" href={app.site}>
                  Go to {app.name}
                </a>
              ) : null}
            </div>
            <div className="apps-pictures">
              {app.pictures.map((picture) => (
                <img key={picture.src} loading="lazy" {...picture} />
              ))}
            </div>
          </section>,
        ])}
      </div>
    </div>
  )
}
