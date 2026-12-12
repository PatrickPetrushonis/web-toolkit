import type { MouseEvent } from 'react';
import { Link, useLocation } from 'react-router-dom';

import { HEADER_NAV } from '../utils/nav.config';

// One menu entry. kind 'anchor' links to an element of the home page, written '#id': on the home
// page the click scrolls to it, and elsewhere the link opens '/#id'. kind 'page' is a route of the
// site, reached by client-side navigation. kind 'external' is another site. button draws the
// entry as a plain .button; primary draws it as a .button with the primary look of the
// site's nav styles.
export interface NavItem {
  kind: 'anchor' | 'page' | 'external';
  label: string;
  href: string;
  button?: boolean;
  primary?: boolean;
}

interface NavProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

// The header menu: a list that opens from a hamburger on narrow screens and a row on wide ones.
// It renders nothing when HEADER_NAV is empty (utils/nav.config.ts). Header holds the open
// state, so a click on the logo closes the menu too; an entry closes it when chosen.
export function Nav({ open, onOpenChange }: NavProps) {
  const isHomePage = useLocation().pathname === '/';

  if (HEADER_NAV.length === 0) return null;

  const closeMenu = () => onOpenChange(false);

  const handleAnchorClick = (event: MouseEvent<HTMLAnchorElement>) => {
    event.preventDefault();
    closeMenu();
    const target = event.currentTarget.getAttribute('href') ?? '';
    if (!target) return;
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    document.querySelector(target)?.scrollIntoView({ behavior: reduced ? 'auto' : 'smooth' });
  };

  const renderItem = (item: NavItem) => {
    const className = item.primary ? 'button nav__primary' : item.button ? 'button' : 'nav__link';
    if (item.kind === 'page') {
      return (
        <Link className={className} to={item.href} onClick={closeMenu}>
          {item.label}
        </Link>
      );
    }
    if (item.kind === 'anchor') {
      return isHomePage ? (
        <a className={className} href={item.href} onClick={handleAnchorClick}>
          {item.label}
        </a>
      ) : (
        <Link className={className} to={`/${item.href}`} onClick={closeMenu}>
          {item.label}
        </Link>
      );
    }
    return (
      <a className={className} href={item.href}>
        {item.label}
      </a>
    );
  };

  return (
    <div className="nav__container">
      <div className="nav__toggle">
        <input
          className="nav__toggle-switch"
          type="checkbox"
          name="nav-toggle"
          aria-label={open ? 'Close navigation menu' : 'Open navigation menu'}
          aria-expanded={open}
          checked={open}
          onChange={(event) => onOpenChange(event.target.checked)}
        />
        <span className="nav__toggle-icon" />
      </div>
      <ul className={open ? 'nav__menu is-open' : 'nav__menu'}>
        {HEADER_NAV.map((item) => (
          <li key={`${item.kind}:${item.href}`}>{renderItem(item)}</li>
        ))}
      </ul>
    </div>
  );
}
