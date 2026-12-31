"use client"
import { createContext, useContext, useEffect, useState, type ReactNode } from "react"
const hindi: Record<string,string> = {
  "All":"सभी","Headphones":"हेडफ़ोन","Accessories":"एक्सेसरीज़","Categories":"श्रेणियाँ","Search":"खोजें","Wishlist":"पसंदीदा","Cart":"कार्ट","My orders":"मेरे ऑर्डर","Your orders":"आपके ऑर्डर","Shopping cart":"शॉपिंग कार्ट","Your account":"आपका खाता","Explore":"देखें","Information":"जानकारी","Contact us":"संपर्क करें","Shipping information":"डिलीवरी की जानकारी","Returns information":"वापसी की जानकारी","Privacy policy":"गोपनीयता नीति","Terms of service":"सेवा की शर्तें","Contact support":"सहायता से संपर्क करें","Sign in":"साइन इन","Addresses":"पते","Returns":"वापसी","Logout":"लॉग आउट","Welcome back":"फिर से स्वागत है","Resume shopping":"खरीदारी जारी रखें","Your shopping bag is still saved":"आपका शॉपिंग बैग अभी भी सहेजा हुआ है",
  "Home":"होम","Shop All":"सभी उत्पाद","Shop all":"सभी उत्पाद","Watches":"घड़ियाँ","Audio":"ऑडियो","Deals":"ऑफ़र","Attar":"इत्र","Attar & Ittar":"इत्र","New arrivals":"नए उत्पाद","My Account":"मेरा खाता","Login / Sign Up":"लॉग इन / साइन अप","My Orders":"मेरे ऑर्डर","Shopping bag":"शॉपिंग बैग","Explore products":"उत्पाद देखें","Proceed to checkout":"चेकआउट करें","Continue shopping":"खरीदारी जारी रखें","Your bag is waiting":"आपका बैग खाली है","Order summary":"ऑर्डर सारांश","Save for later":"बाद के लिए सहेजें","Remove":"हटाएँ","Clear bag":"बैग खाली करें","View your saved products":"सहेजे गए उत्पाद देखें","Sell on Timora":"टिमोरा पर बेचें"
}
type Language = "en" | "hi"
const LanguageContext = createContext<{language:Language;setLanguage:(value:Language)=>void;t:(value:string)=>string}>({language:"en",setLanguage:()=>{},t:value=>value})
export function LanguageProvider({children}:{children:ReactNode}){
  const [language,setLanguageState]=useState<Language>("en")
  useEffect(()=>{try{if(localStorage.getItem("timora-language")==="hi")setLanguageState("hi")}catch{}},[])
  function setLanguage(value:Language){setLanguageState(value);try{localStorage.setItem("timora-language",value)}catch{}}
  return <LanguageContext.Provider value={{language,setLanguage,t:value=>language==="hi"?(hindi[value]??value):value}}>{children}</LanguageContext.Provider>
}
export function useLanguage(){return useContext(LanguageContext)}
export function LanguageSwitch(){const {language,setLanguage}=useLanguage();return <label className="inline-flex items-center gap-2 text-xs text-white/70"><span className="sr-only">Navigation and shopping bag language</span><select aria-label="Navigation and shopping bag language" value={language} onChange={e=>setLanguage(e.target.value==="hi"?"hi":"en")} className="min-h-10 rounded-lg border border-white/15 bg-[#11110f] px-2 text-xs text-white"><option value="en">English</option><option value="hi">हिन्दी</option></select></label>}
