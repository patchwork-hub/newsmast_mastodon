/* Runs inside a Mastodon host with the gem installed, with Mastodon's own
   Vitest setup. .github/workflows/upgrade-verification.yml copies it to
   app/javascript/mastodon/features/compose/components/__tests__/. */
import { IntlProvider } from 'react-intl';

import { fromJS } from 'immutable';

import { changeComposeFederated, submitCompose } from 'mastodon/actions/compose';
import api from 'mastodon/api';
import messages from 'mastodon/locales/en.json';
import { composeReducer } from 'mastodon/reducers/compose';
import { fireEvent, render, screen } from '@/testing/rendering';

import FederatedDropdown from '../federated_dropdown';

vi.mock('mastodon/api', async (importOriginal) => ({
  ...(await importOriginal()),
  default: vi.fn(),
}));

const renderDropdown = (props) => render(
  <IntlProvider locale='en' messages={messages}>
    <FederatedDropdown federated onChange={vi.fn()} {...props} />
  </IntlProvider>,
);

describe('<FederatedDropdown />', () => {
  it('gives each choice its own label and description from en.json', () => {
    renderDropdown();
    expect(screen.getByRole('button').textContent).toBe('Federated');

    fireEvent.click(screen.getByRole('button'));

    expect(screen.getAllByRole('option').map((option) => option.textContent)).toEqual([
      'FederatedAllow post to reach other instances',
      'Local OnlyRestrict this post only to my instance',
    ]);
  });

  it('reports the local-only choice', () => {
    const onChange = vi.fn();
    renderDropdown({ onChange });

    fireEvent.click(screen.getByRole('button'));
    fireEvent.click(screen.getAllByRole('option')[1]);

    expect(onChange).toHaveBeenCalledWith(false);
  });
});

describe('posting', () => {
  const submitted = (federated) => {
    const request = vi.fn(() => new Promise(() => {}));
    api.mockReturnValue({ request });

    let compose = composeReducer(undefined, { type: '@@INIT' }).set('text', 'A synthetic post');
    compose = composeReducer(compose, changeComposeFederated(federated));
    submitCompose()(vi.fn(), () => fromJS({}).set('compose', compose));

    expect(request).toHaveBeenCalledTimes(1);
    return request.mock.calls[0][0];
  };

  it('sends local_only for a local-only post', () => {
    expect(submitted(false)).toMatchObject({ url: '/api/v1/statuses', method: 'post', data: { status: 'A synthetic post', local_only: true } });
  });

  it('sends a federated post without local_only', () => {
    expect(submitted(true).data.local_only).toBe(false);
  });
});
