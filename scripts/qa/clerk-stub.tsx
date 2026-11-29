import type { ReactNode } from '../../web/node_modules/@types/react/index'
const requested = new URLSearchParams(location.search).get('qa_user')
if (requested && /^[1-9][0-9]{0,5}$/.test(requested)) sessionStorage.setItem('qa_user', requested)
const id = sessionStorage.getItem('qa_user')
const getToken = async () => id ? `test_token_${id}` : null
const user = id ? { id: `qa_${id}`, hasImage: false, imageUrl: '', firstName: 'QA' } : null
async function signOut() { sessionStorage.removeItem('qa_user'); location.href = '/' }
export const useAuth = () => ({ isLoaded: true, isSignedIn: !!id, getToken, signOut })
export const useUser = () => ({ isLoaded: true, isSignedIn: !!id, user })
export const useClerk = () => ({ openUserProfile() {}, signOut })
export const ClerkProvider = ({ children }: { children: ReactNode }) => children
export const ClerkFailed = () => null
export const ClerkLoading = () => null
export const SignIn = () => <div><p>Local QA: synthetic identity only.</p><button onClick={() => {
  sessionStorage.setItem('qa_user', import.meta.env.VITE_QA_SIGN_IN_USER)
  location.reload()
}}>Sign in as synthetic student</button></div>
export const SignUp = SignIn
