import type { Ref } from 'react';

import { FOOTER_LINE_ONE, FOOTER_LINE_TWO } from '../utils/footer.config';

interface FooterProps {
  ref: Ref<HTMLDivElement>;
}

export function Footer({ ref }: FooterProps) {
  return (
    <div className="footer-container" ref={ref}>
      <div className="footer-controls">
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
