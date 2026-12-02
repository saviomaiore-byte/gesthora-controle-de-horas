// Excel e Sheets tratam como fórmula a célula iniciada por = + - @ (ou tab/CR),
// mesmo entre aspas. Títulos de páginas e nomes são texto de terceiros.
export function csvCell(v:string):string{
 const segura=/^[=+\-@\t\r]/.test(v)?`'${v}`:v;
 return /[;"\r\n]/.test(segura)?`"${segura.replace(/"/g,'""')}"`:segura;
}
