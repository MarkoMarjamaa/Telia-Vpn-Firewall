# Telia-Vpn-Firewall
Creates firewall rule for OpenVPN to allow access from only listed networks (like Telia)

Skripti on suomeksi, koska tein tämän nyt lähinnä Telian verkossa toimivaksi, kun muissa en ole testannut. 
OpenVPN näytti saavan n. 8 koputtelua päivässä, mikä ei ole paljoa, mutta kun avaan VPN yhteyden vain kännykästä Telian verkosta, niin antamalla palomuurioikeudet vain Telian verkosta tuleville vähennän hyökkäyspinta-alaa paljon. Miljoona konetta on vähemmän kuin miljardi. Skripti päivittää nyt listan kerran viikossa, mutta voin esimerkiksi antaa Telegrammin kautta Hermekselle käskyn päivittää manuaalisesti, jos ei yhteys onnistu. 

Skripti toimii Rpi4:ssä. 
