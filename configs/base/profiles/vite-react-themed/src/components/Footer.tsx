import { Fragment } from 'react';
import type { Ref } from 'react';

import {
  FOOTER_LINE_ONE,
  FOOTER_LINE_TWO,
  FOOTER_NOTES,
  FOOTER_SOCIAL,
} from '../utils/footer.config';

// One social link of the footer. The icon names a drawing in SOCIAL_ICONS.
export interface FooterSocial {
  label: string;
  href: string;
  icon: 'instagram' | 'linkedin';
}

interface FooterProps {
  ref: Ref<HTMLDivElement>;
}

// Icons of FOOTER_SOCIAL, drawn on a 24px grid in the text color.
const SOCIAL_ICONS = {
  instagram: (
    <svg viewBox="0 0 24 24" aria-hidden="true" focusable="false">
      <path d="M7.5 2h9A5.5 5.5 0 0 1 22 7.5v9a5.5 5.5 0 0 1-5.5 5.5h-9A5.5 5.5 0 0 1 2 16.5v-9A5.5 5.5 0 0 1 7.5 2zm0 2A3.5 3.5 0 0 0 4 7.5v9A3.5 3.5 0 0 0 7.5 20h9a3.5 3.5 0 0 0 3.5-3.5v-9A3.5 3.5 0 0 0 16.5 4zM12 7a5 5 0 1 1 0 10 5 5 0 0 1 0-10zm0 2a3 3 0 1 0 0 6 3 3 0 0 0 0-6zm5.25-3.25a1.25 1.25 0 1 1 0 2.5 1.25 1.25 0 0 1 0-2.5z" />
    </svg>
  ),
  linkedin: (
    <svg viewBox="0 0 24 24" aria-hidden="true" focusable="false">
      <circle cx="6" cy="5.5" r="2" />
      <rect x="4" y="9" width="4" height="11" />
      <path d="M10 9h3.8v1.6c.5-.9 1.7-1.9 3.6-1.9 3.8 0 4.6 2.5 4.6 5.7V20h-4v-5.2c0-1.2 0-2.8-1.7-2.8-1.8 0-2.1 1.3-2.1 2.7V20H10z" />
    </svg>
  ),
} as const;

// The social icon list and the notes render only when FOOTER_SOCIAL and FOOTER_NOTES
// (utils/footer.config.ts) are not empty.
export function Footer({ ref }: FooterProps) {
  return (
    <div className="footer-container" ref={ref}>
      <div className="footer-controls">
        {FOOTER_SOCIAL.length > 0 && (
          <ul className="social-icon__container">
            {FOOTER_SOCIAL.map(({ label, href, icon }) => (
              <li className="social-icon" key={label}>
                <a href={href} target="_blank" rel="noopener noreferrer" aria-label={label}>
                  {SOCIAL_ICONS[icon]}
                </a>
              </li>
            ))}
          </ul>
        )}
        {FOOTER_NOTES.length > 0 && (
          <>
            <span className="footer-signature">
              {FOOTER_NOTES.map((note, index) => (
                <Fragment key={note}>
                  {index > 0 && <br />}
                  {note}
                </Fragment>
              ))}
            </span>
            <br />
          </>
        )}
        <span className="footer-signature">
          {FOOTER_LINE_ONE}
          <br className="mobile-only" />
          <span className="hide-on-mobile__inline">&nbsp;</span>
          {FOOTER_LINE_TWO}
        </span>
      </div>
    </div>
  );
}
